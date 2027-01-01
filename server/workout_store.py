"""Atomic, token-scoped workout operations on the shared v2 sync snapshot."""

import hashlib
import json
from collections.abc import Callable
from dataclasses import dataclass
from typing import Annotated
from uuid import UUID

from api_tokens import PREFIX
from db import db_cursor
from fastapi import Depends, Header, HTTPException, Request, Response
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from psycopg2.extras import Json
from security import hash_token

bearer = HTTPBearer(
    scheme_name="WorkoutToken",
    auto_error=False,
    description="API token issued in Quadrille Settings",
)


def authenticate(
    response: Response,
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
) -> str:
    response.headers["Cache-Control"] = "no-store"
    if not credentials or not credentials.credentials.startswith(PREFIX):
        raise HTTPException(401, "Supply a Quadrille API token")
    return hash_token(credentials.credentials)


@dataclass(frozen=True)
class Snapshot:
    token_hash: str
    revision: int | None = None
    key: str | None = None
    fingerprint: str | None = None

    def run(
        self, action: Callable[[dict], object], *, destructive: bool = False
    ) -> dict:
        write = self.revision is not None
        with db_cursor(commit=True, dict_rows=True) as cur:
            # Lock in the same order as account reset. This also serializes
            # first writes to accounts that have never uploaded a snapshot.
            cur.execute(
                """
                SELECT u.id, t.id AS token_id, t.access FROM users u
                JOIN api_tokens t ON t.user_id=u.id
                WHERE t.token_hash=%s AND t.revoked_at IS NULL AND t.expires_at>now()
                  AND u.email_verified_at IS NOT NULL AND u.disabled_at IS NULL
                FOR UPDATE OF u,t""",
                (self.token_hash,),
            )
            owner = cur.fetchone()
            if not owner:
                raise HTTPException(401, "Invalid, revoked or expired API token")
            uid, token = owner["id"], owner["token_id"]
            if (write and owner["access"] == "read") or (
                destructive and owner["access"] != "delete"
            ):
                raise HTTPException(403, "This token does not allow this action")
            cur.execute(
                "UPDATE api_tokens SET last_used_at=now() WHERE id=%s", (token,)
            )
            if write:
                cur.execute(
                    "SELECT fingerprint,result FROM workout_requests "
                    "WHERE token_id=%s AND request_id=%s",
                    (token, self.key),
                )
                previous = cur.fetchone()
                if previous:
                    if previous["fingerprint"] != self.fingerprint:
                        raise HTTPException(
                            409, "Request ID was used for different inputs"
                        )
                    return previous["result"]
            cur.execute(
                "SELECT revision,updated_at,payload FROM user_sync_state "
                "WHERE user_id=%s FOR UPDATE",
                (uid,),
            )
            state = cur.fetchone()
            revision = state["revision"] if state else 0
            if write and self.revision != revision:
                raise HTTPException(
                    409, "Cloud revision changed. Read again before editing."
                )
            payload = (
                state["payload"]
                if state
                else {"format": "quadrille.backup", "version": 2, "tables": {}}
            )
            result = action(payload["tables"])
            if write:
                cur.execute(
                    """
                    INSERT INTO user_sync_state(user_id,payload,revision) VALUES (%s,%s,1)
                    ON CONFLICT(user_id) DO UPDATE SET payload=excluded.payload,
                    revision=user_sync_state.revision+1, updated_at=clock_timestamp()
                    RETURNING revision,updated_at""",
                    (uid, Json(payload)),
                )
                state = cur.fetchone()
            reply = {
                "revision": state["revision"] if state else 0,
                "updatedAt": state["updated_at"].isoformat() if state else None,
                "result": result,
            }
            if write:
                cur.execute(
                    "INSERT INTO workout_requests(token_id,request_id,fingerprint,result) "
                    "VALUES (%s,%s,%s,%s)",
                    (token, self.key, self.fingerprint, Json(reply)),
                )
            return reply


def read_snapshot(token_hash: Annotated[str, Depends(authenticate)]) -> Snapshot:
    return Snapshot(token_hash)


async def write_snapshot(
    request: Request,
    token_hash: Annotated[str, Depends(authenticate)],
    revision: Annotated[int, Header(alias="X-Quadrille-Revision", ge=0)],
    key: Annotated[UUID, Header(alias="Idempotency-Key")],
) -> Snapshot:
    body = await request.body()
    if body and request.method == "DELETE":
        raise HTTPException(422, "DELETE requires no request body")
    try:
        data = json.loads(body) if body else None
    except (ValueError, UnicodeDecodeError) as exc:
        raise HTTPException(422, "Expected JSON input") from exc
    inputs = [
        request.method,
        request.url.path,
        request.url.query,
        revision,
        data,
    ]
    digest = hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()
    return Snapshot(token_hash, revision, str(key), digest)


Read = Annotated[Snapshot, Depends(read_snapshot)]
Write = Annotated[Snapshot, Depends(write_snapshot)]
