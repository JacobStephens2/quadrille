"""Private, account-independent requests for the iOS beta."""
import logging
import os

from fastapi import APIRouter, BackgroundTasks, HTTPException, Request
from pydantic import BaseModel, ConfigDict, EmailStr

from auth import BASE_URL, _rate_limit
from db import db_cursor
from mailer import send_testflight_request

router = APIRouter()


class InviteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    email: EmailStr


def _notify(inbox: str, email: str) -> None:
    try:
        send_testflight_request(inbox, email)
    except Exception:
        # The request is already saved. Keep addresses out of service logs.
        logging.getLogger(__name__).warning("TestFlight request notification failed")


@router.post("/testflight/requests")
def request_invite(body: InviteRequest, request: Request, tasks: BackgroundTasks) -> dict:
    allowed = {BASE_URL.rstrip("/")}
    if "https://quadrille.app" in allowed:
        allowed.add("https://www.quadrille.app")
    if request.headers.get("origin") not in allowed:
        raise HTTPException(status_code=403, detail="Bad origin")
    ip = request.client.host if request.client else "unknown"
    if not _rate_limit(ip, "testflight_request", max_count=5, window_seconds=3600):
        raise HTTPException(status_code=429, detail="Too many requests")

    with db_cursor(commit=True) as cur:
        cur.execute(
            "INSERT INTO testflight_requests (email) VALUES (%s) "
            "ON CONFLICT (email) DO NOTHING",
            (body.email,),
        )
        created = cur.rowcount == 1

    inbox = os.environ.get("QUADRILLE_TESTFLIGHT_INBOX", "").strip()
    if created and inbox:
        tasks.add_task(_notify, inbox, body.email)
    # Don't disclose whether this address has already requested an invite.
    return {"ok": True}
