"""Workout logs that users have chosen to share, used to measure the coach.

A row in `shared_workout_logs` is the consent record: it exists only while the
user is sharing, and stopping or deleting the account removes it. The log
arrives already stripped by the app (no dates, notes, names or ids), and these
models refuse any field they do not know, so a client cannot send more.
"""
import json
import os
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, Header, HTTPException
from pydantic import BaseModel, ConfigDict, Field, StrictBool

from auth import _rate_limit, current_user, current_user_mutating
from db import db_cursor
from sync_user import require_expected_account, require_verified

router = APIRouter(prefix="/research", tags=["research"])

CONSENT_VERSION = 1
MAX_SETS = 100_000

Count = Annotated[int, Field(ge=0, le=100_000)]
Number = Annotated[float, Field(ge=-10_000, le=10_000, allow_inf_nan=False)]


def available() -> bool:
    """Off until the owner sets it, so a deploy alone never starts collecting."""
    return os.environ.get("QUADRILLE_LOG_SHARING", "").strip().lower() == "on"


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class SharedSet(_Strict):
    n: Annotated[int, Field(ge=1, le=1000)]
    w: Number | None
    unit: Literal["lb", "kg"]
    r: Count | None
    left: Count | None
    right: Count | None
    rpe: Annotated[float, Field(ge=0, le=10)] | None
    at: Annotated[int, Field(ge=0, le=86_400)] | None


class SharedExercise(_Strict):
    name: Annotated[str, Field(min_length=1, max_length=80)]
    category: Annotated[str, Field(max_length=30, pattern=r"^[A-Za-z]+$")] | None
    loadKind: Annotated[str, Field(max_length=30, pattern=r"^[A-Za-z]+$")]
    unilateral: StrictBool
    plannedSets: Count
    repMin: Count | None
    repMax: Count | None
    holdMin: Count | None
    holdMax: Count | None
    rest: Count
    superset: Count | None
    sets: Annotated[list[SharedSet], Field(max_length=60)]


class SharedWorkout(_Strict):
    day: Count
    minutes: Annotated[int, Field(ge=0, le=1440)] | None
    beforeCoach: StrictBool
    exercises: Annotated[list[SharedExercise], Field(max_length=60)]


class SharedLog(_Strict):
    version: Literal[1]
    workouts: Annotated[list[SharedWorkout], Field(max_length=3000)]


class Consent(_Strict):
    version: Literal[1]
    adult: StrictBool


class ShareBody(_Strict):
    consent: Consent | None
    log: SharedLog


def _status(cur, user_id: str) -> dict:
    cur.execute(
        "SELECT consented_at, updated_at, workouts FROM shared_workout_logs "
        "WHERE user_id = %s",
        (user_id,),
    )
    row = cur.fetchone()
    return {
        "available": available(),
        "sharing": row is not None,
        "sharedAt": row["consented_at"].isoformat() if row else None,
        "updatedAt": row["updated_at"].isoformat() if row else None,
        "workouts": row["workouts"] if row else 0,
    }


ExpectedAccount = Annotated[
    str | None, Header(alias="X-Quadrille-Expected-Account")
]


@router.get("/log")
def get_shared_log(
    user: dict = Depends(current_user), expected_account: ExpectedAccount = None
) -> dict:
    require_verified(user)
    require_expected_account(user, expected_account)
    with db_cursor(dict_rows=True) as cur:
        return _status(cur, user["user_id"])


@router.put("/log")
def put_shared_log(
    body: ShareBody,
    user: dict = Depends(current_user_mutating),
    expected_account: ExpectedAccount = None,
) -> dict:
    require_verified(user)
    require_expected_account(user, expected_account)
    if body.consent is not None:
        if not available():
            raise HTTPException(status_code=503, detail="Log sharing is not open")
        if not body.consent.adult:
            raise HTTPException(
                status_code=403, detail="Sharing is for people 18 or older"
            )
    workouts = body.log.workouts
    if sum(len(e.sets) for w in workouts for e in w.exercises) > MAX_SETS:
        raise HTTPException(status_code=413, detail="That log is too long to share")
    if not _rate_limit(user["user_id"], "share_log", max_count=30, window_seconds=3600):
        raise HTTPException(status_code=429, detail="Too many attempts, try later")

    log = json.dumps(body.log.model_dump())
    with db_cursor(commit=True, dict_rows=True) as cur:
        if body.consent is not None:
            cur.execute(
                """
                INSERT INTO shared_workout_logs
                    (user_id, consent_version, log, workouts)
                VALUES (%s, %s, %s, %s)
                ON CONFLICT (user_id) DO UPDATE
                  SET consent_version = EXCLUDED.consent_version,
                      log = EXCLUDED.log,
                      workouts = EXCLUDED.workouts,
                      updated_at = now()
                """,
                (user["user_id"], body.consent.version, log, len(workouts)),
            )
        elif available() and workouts:
            # Update only: a refresh still in flight when the user stops
            # sharing must not bring the log back.
            cur.execute(
                "UPDATE shared_workout_logs SET log = %s, workouts = %s, "
                "updated_at = now() WHERE user_id = %s",
                (log, len(workouts), user["user_id"]),
            )
        return _status(cur, user["user_id"])


@router.delete("/log")
def delete_shared_log(
    user: dict = Depends(current_user_mutating),
    expected_account: ExpectedAccount = None,
) -> dict:
    # Works for anyone signed in, whether or not sharing is open.
    require_expected_account(user, expected_account)
    with db_cursor(commit=True, dict_rows=True) as cur:
        cur.execute(
            "DELETE FROM shared_workout_logs WHERE user_id = %s", (user["user_id"],)
        )
        return _status(cur, user["user_id"])
