"""Per-account Web Push: subscriptions + deadline scheduling, keyed by user.

Replaces the legacy shared-token push. Auth comes from the account session
(cookie on web / Bearer on mobile). Schedules an asyncio task that fires a
pywebpush notification at the rest deadline to all of the user's subscriptions.
Single uvicorn worker, in-memory — lost on restart, fine for short rests.
"""
import asyncio
import os
import time
import uuid

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel
from pywebpush import WebPushException

from auth import current_user
from db import db_cursor
from push_endpoint import deliver_stored_subscription, require_accepted_push_endpoint
from push_seq import accept_push_seq, parse_push_seq
from sync_user import require_expected_account

router = APIRouter(prefix="/push", tags=["push"])

VAPID_PUBLIC_KEY = os.environ.get("VAPID_PUBLIC_KEY", "")
VAPID_PRIVATE_PEM = os.environ.get("VAPID_PRIVATE_PEM", "")
VAPID_SUB = os.environ.get("VAPID_SUB", "mailto:admin@quadrille.app")

# user_id -> pending rest-complete task.
_scheduled: "dict[str, asyncio.Task]" = {}
# user_id -> last applied client sequence. Same lifetime as _scheduled.
_push_seq: dict[str, int] = {}


class Subscription(BaseModel):
    endpoint: str
    keys: dict
    ticket: str
    deviceId: str | None = None


class SubscriptionEndpoint(BaseModel):
    endpoint: str


class ScheduleBody(BaseModel):
    timestamp: int  # epoch ms of the rest deadline
    title: str
    body: str


def _require_vapid() -> None:
    if not VAPID_PUBLIC_KEY or not VAPID_PRIVATE_PEM:
        raise HTTPException(status_code=503, detail="Push not configured")


def _ticket_id(value: str) -> str:
    """Canonical ticket id, or 409 when it is not one this server issued."""
    try:
        return str(uuid.UUID(value))
    except (ValueError, AttributeError, TypeError):
        raise HTTPException(
            status_code=409, detail="Push subscribe ticket is no longer valid"
        )


def _lock_subscribe_tickets(cur, user_id: str) -> None:
    """Serialize ticket issue, use, and removal for one account.

    A subscribe PUT that already left the browser has to lose to removal
    even when the two transactions overlap.
    """
    cur.execute(
        "SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))",
        (str(user_id),),
    )


@router.get("/key")
def push_key(user: dict = Depends(current_user)) -> dict:
    _require_vapid()
    with db_cursor(commit=True) as cur:
        _lock_subscribe_tickets(cur, user["user_id"])
        cur.execute(
            """
            INSERT INTO user_push_subscribe_tickets (user_id)
            VALUES (%s)
            RETURNING id
            """,
            (user["user_id"],),
        )
        ticket = str(cur.fetchone()[0])
    return {"key": VAPID_PUBLIC_KEY, "ticket": ticket}


@router.put("/subscription")
def put_subscription(
    sub: Subscription, user: dict = Depends(current_user)
) -> dict:
    """Store the caller's subscription.

    A stored endpoint changes for its owning account, or moves to the caller
    when the request carries the row's stored p256dh and auth keys. Any other
    write is a 409 and leaves the row unchanged. ticket comes from
    GET /push/key and is spent here. Removal deletes unused tickets, so a
    subscribe that fetched its key before removal cannot store the endpoint.
    """
    _require_vapid()
    require_accepted_push_endpoint(sub.endpoint)
    ticket = _ticket_id(sub.ticket)
    with db_cursor(commit=True) as cur:
        _lock_subscribe_tickets(cur, user["user_id"])
        cur.execute(
            """
            SELECT id FROM user_push_subscribe_tickets
            WHERE id = %s AND user_id = %s
            FOR UPDATE
            """,
            (ticket, user["user_id"]),
        )
        if cur.fetchone() is None:
            raise HTTPException(
                status_code=409, detail="Push subscribe ticket is no longer valid"
            )
        cur.execute(
            """
            INSERT INTO user_push_subscriptions (user_id, device_id, endpoint, p256dh, auth)
            VALUES (%s, %s, %s, %s, %s)
            ON CONFLICT (endpoint) DO UPDATE
              SET user_id = EXCLUDED.user_id,
                  device_id = EXCLUDED.device_id,
                  p256dh = EXCLUDED.p256dh,
                  auth = EXCLUDED.auth,
                  last_seen_at = now()
              WHERE user_push_subscriptions.user_id = EXCLUDED.user_id
                 OR (user_push_subscriptions.p256dh = EXCLUDED.p256dh
                     AND user_push_subscriptions.auth = EXCLUDED.auth)
            RETURNING id
            """,
            (user["user_id"], sub.deviceId, sub.endpoint,
             sub.keys.get("p256dh"), sub.keys.get("auth")),
        )
        if cur.fetchone() is None:
            raise HTTPException(
                status_code=409, detail="Push subscription belongs to another account"
            )
        cur.execute(
            "DELETE FROM user_push_subscribe_tickets WHERE id = %s AND user_id = %s",
            (ticket, user["user_id"]),
        )
    return {"ok": True}


@router.delete("/subscription")
def delete_subscription(
    sub: SubscriptionEndpoint, user: dict = Depends(current_user)
) -> dict:
    """Remove the caller's stored subscription for this endpoint only.

    Also deletes subscribe tickets this account has not used yet, so a
    subscribe PUT that started before this removal cannot store the endpoint
    again. Other endpoints for the same account, and every other account's
    rows, stay. A missing row is a no-op so sign-out can retry.
    """
    _require_vapid()
    require_accepted_push_endpoint(sub.endpoint)
    with db_cursor(commit=True) as cur:
        _lock_subscribe_tickets(cur, user["user_id"])
        cur.execute(
            "DELETE FROM user_push_subscribe_tickets WHERE user_id = %s",
            (user["user_id"],),
        )
        cur.execute(
            """
            DELETE FROM user_push_subscriptions
            WHERE user_id = %s AND endpoint = %s
            """,
            (user["user_id"], sub.endpoint),
        )
    return {"ok": True}


def _read_push_seq(raw: str | None) -> int | None:
    try:
        return parse_push_seq(raw)
    except ValueError:
        raise HTTPException(status_code=400, detail="Invalid push sequence") from None


@router.post("/schedule")
async def schedule_push(
    body: ScheduleBody,
    user: dict = Depends(current_user),
    push_seq: str | None = Header(None, alias="X-Quadrille-Push-Seq"),
    expected_account: str | None = Header(None, alias="X-Quadrille-Expected-Account"),
) -> dict:
    _require_vapid()
    require_expected_account(user, expected_account)
    uid = user["user_id"]
    seq = _read_push_seq(push_seq)
    if not accept_push_seq(_push_seq, uid, seq):
        return {"ok": True, "ignored": True}
    delay = max(0.0, body.timestamp / 1000.0 - time.time())
    _cancel_scheduled(uid)
    _scheduled[uid] = asyncio.create_task(
        _fire_after(delay, uid, body.title, body.body)
    )
    return {"ok": True, "delaySeconds": delay}


@router.post("/cancel")
async def cancel_push(
    user: dict = Depends(current_user),
    push_seq: str | None = Header(None, alias="X-Quadrille-Push-Seq"),
) -> dict:
    uid = user["user_id"]
    seq = _read_push_seq(push_seq)
    if not accept_push_seq(_push_seq, uid, seq):
        return {"ok": True, "ignored": True}
    _cancel_scheduled(uid)
    return {"ok": True}


def _cancel_scheduled(uid: str) -> None:
    task = _scheduled.pop(uid, None)
    if task is not None and not task.done():
        task.cancel()


async def _fire_after(delay: float, uid: str, title: str, body: str) -> None:
    try:
        await asyncio.sleep(delay)
    except asyncio.CancelledError:
        return
    loop = asyncio.get_event_loop()
    await loop.run_in_executor(None, _send_to_user, uid, title, body)
    _scheduled.pop(uid, None)


def _send_to_user(uid: str, title: str, body: str) -> None:
    with db_cursor(dict_rows=True) as cur:
        cur.execute(
            "SELECT endpoint, p256dh, auth FROM user_push_subscriptions WHERE user_id = %s",
            (uid,),
        )
        subs = cur.fetchall()
    for sub in subs:
        try:
            deliver_stored_subscription(
                sub,
                title,
                body,
                vapid_private_key=VAPID_PRIVATE_PEM,
                vapid_claims={"sub": VAPID_SUB},
            )
        except WebPushException as exc:
            if getattr(exc.response, "status_code", None) in (404, 410):
                with db_cursor(commit=True) as cur:
                    cur.execute(
                        "DELETE FROM user_push_subscriptions WHERE endpoint = %s",
                        (sub["endpoint"],),
                    )
        except Exception:
            pass
