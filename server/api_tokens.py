"""Owner-only management of delegated credentials. Plaintext is returned once."""

from typing import Annotated, Literal
from uuid import UUID

from auth import _rate_limit, current_user, current_user_mutating
from db import db_cursor
from fastapi import APIRouter, Depends, Header, HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field
from security import hash_token, new_opaque_token
from sync_user import _require_verified, require_expected_account

router = APIRouter(prefix="/account/api-tokens", tags=["API token management"])
PREFIX = "quad_"
Access = Literal["read", "edit", "delete"]


class CreateToken(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)
    name: str = Field(min_length=1, max_length=80)
    access: Access = "read"
    days: Literal[30, 90, 365] = 90


def owner(user: dict, expected: str, response: Response) -> str:
    _require_verified(user)
    require_expected_account(user, expected)
    response.headers["Cache-Control"] = "no-store"
    return user["user_id"]


COLUMNS = """id, name, access, created_at AS "createdAt",
             expires_at AS "expiresAt", last_used_at AS "lastUsedAt",
             (expires_at <= now()) AS expired"""


@router.get("")
def list_tokens(
    response: Response,
    user: Annotated[dict, Depends(current_user)],
    expected: str = Header(alias="X-Quadrille-Expected-Account"),
):
    uid = owner(user, expected, response)
    with db_cursor(dict_rows=True) as cur:
        cur.execute(
            f"SELECT {COLUMNS} FROM api_tokens WHERE user_id=%s "
            "AND revoked_at IS NULL ORDER BY created_at DESC",
            (uid,),
        )
        return {"tokens": cur.fetchall()}


@router.post("", status_code=201)
def create_token(
    body: CreateToken,
    response: Response,
    user: Annotated[dict, Depends(current_user_mutating)],
    expected: str = Header(alias="X-Quadrille-Expected-Account"),
):
    uid = owner(user, expected, response)
    if not _rate_limit(uid, "create_api_token", 30, 3600):
        raise HTTPException(429, "Too many tokens created. Try again later.")
    secret = PREFIX + new_opaque_token()
    with db_cursor(commit=True, dict_rows=True) as cur:
        # Match the account -> session lock order of password reset and logout-all.
        cur.execute(
            "SELECT id FROM users WHERE id=%s AND disabled_at IS NULL "
            "AND email_verified_at IS NOT NULL FOR UPDATE",
            (uid,),
        )
        if not cur.fetchone():
            raise HTTPException(403, "A verified account is required")
        cur.execute(
            """SELECT id FROM auth_sessions WHERE id=%s AND user_id=%s
                       AND revoked_at IS NULL AND idle_expires_at > now()
                       AND absolute_expires_at > now() FOR UPDATE""",
            (user["session_id"], uid),
        )
        if not cur.fetchone():
            raise HTTPException(401, "Sign in again")
        # Preserve expired token labels for the owner, but drop replay data.
        cur.execute(
            "DELETE FROM workout_requests WHERE token_id IN "
            "(SELECT id FROM api_tokens WHERE user_id=%s AND expires_at<=now())",
            (uid,),
        )
        cur.execute(
            f"""INSERT INTO api_tokens(user_id, name, access, token_hash, expires_at)
                        VALUES (%s,%s,%s,%s,now()+make_interval(days => %s))
                        RETURNING {COLUMNS}""",
            (uid, body.name, body.access, hash_token(secret), body.days),
        )
        return {"token": cur.fetchone(), "secret": secret}


@router.delete("/{token_id}")
def revoke_token(
    token_id: UUID,
    response: Response,
    user: Annotated[dict, Depends(current_user_mutating)],
    expected: str = Header(alias="X-Quadrille-Expected-Account"),
):
    uid = owner(user, expected, response)
    with db_cursor(commit=True) as cur:
        cur.execute(
            """UPDATE api_tokens SET revoked_at=now()
                       WHERE id=%s AND user_id=%s AND revoked_at IS NULL""",
            (str(token_id), uid),
        )
        if not cur.rowcount:
            raise HTTPException(404, "Token not found")
        cur.execute("DELETE FROM workout_requests WHERE token_id=%s", (str(token_id),))
    return {"ok": True}
