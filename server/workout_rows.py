"""Workout row operations. Timestamps must survive a whole-second Drift round trip."""

import time
from uuid import uuid4

from fastapi import HTTPException

EXERCISES = "exercises"
TEMPLATES = "workoutTemplates"
ROWS = "templateExercises"
SESSIONS = "workoutSessions"
MOVES = "sessionExercises"
SETS = "setEntries"
BUSY = "equipmentBusyReports"


def now_ms():
    return int(time.time()) * 1000


def live(tables, table, **criteria):
    return [
        r
        for r in tables.get(table, [])
        if r.get("deletedAt") is None
        and not r.get("archived")
        and all(r.get(k) == v for k, v in criteria.items())
    ]


def find(tables, table, identifier):
    for row in live(tables, table, id=identifier):
        return row
    raise HTTPException(404, f"No live record in {table} with that ID")


def insert(tables, table, **fields):
    now = now_ms()
    row = dict(fields, id=str(uuid4()), createdAt=now, updatedAt=now, deletedAt=None)
    tables.setdefault(table, []).append(row)
    return row


def next_stamp(rows):
    stamp = now_ms()
    for row in rows:
        old = max(row.get("updatedAt") or 0, row.get("deletedAt") or 0)
        stamp = max(stamp, (old // 1000 + 1) * 1000)
    return stamp


def edit(row, **changes):
    row.update(changes, updatedAt=next_stamp([row]))
    return row


def remove(rows):
    stamp = next_stamp(rows)
    for row in rows:
        row.update(updatedAt=stamp, deletedAt=stamp)
    return {"removed": rows[0]["id"]}


def template_rows(t, template_id):
    return sorted(live(t, ROWS, templateId=template_id), key=lambda r: r["sortIndex"])


def duplicate(t, template_id, name):
    source = find(t, TEMPLATES, template_id)
    new = insert(
        t,
        TEMPLATES,
        name=name,
        sortOrder=source["sortOrder"] + 1,
        archived=False,
        dayLabel=source.get("dayLabel"),
        notes=source.get("notes"),
    )
    for row in template_rows(t, template_id):
        insert(t, ROWS, **dict(row, templateId=new["id"]))
    return new


def new_set(t, move, number, unit):
    return insert(
        t,
        SETS,
        sessionExerciseId=move["id"],
        setNumber=number,
        weightUnit=unit,
        weight=None,
        reps=None,
        leftReps=None,
        rightReps=None,
        partials=None,
        pain=None,
        rpe=None,
        status="pending",
        notes=None,
        startedAt=None,
        completedAt=None,
    )


def start(t, template_id, unit):
    template = find(t, TEMPLATES, template_id)
    session = insert(
        t,
        SESSIONS,
        templateId=template_id,
        name=template["name"],
        status="active",
        startedAt=now_ms(),
        completedAt=None,
        generalNotes=template.get("notes"),
    )
    rows = template_rows(t, template_id)
    if sum(r["targetSets"] for r in rows) > 10000:
        raise HTTPException(422, "Too many planned sets")
    for row in rows:
        fields = {
            k: row.get(k)
            for k in (
                "displayName",
                "orderLabel",
                "sortIndex",
                "supersetGroup",
                "repMin",
                "repMax",
                "durationMinSeconds",
                "durationMaxSeconds",
                "isUnilateral",
                "loadKind",
                "uses45LbBarbell",
            )
        }
        move = insert(
            t,
            MOVES,
            **fields,
            sessionId=session["id"],
            sourceTemplateExerciseId=row["id"],
            plannedSets=row["targetSets"],
            plannedRestSeconds=row["restSeconds"],
            plannedNotes=row.get("notes"),
            sessionNotes=None,
        )
        for i in range(1, row["targetSets"] + 1):
            new_set(t, move, i, unit)
    return session


def session_with_status(t, sid, status):
    row = find(t, SESSIONS, sid)
    if row["status"] != status:
        raise HTTPException(409, f"Expected a {status} session")
    return row


def delete_session(t, sid, status):
    session = session_with_status(t, sid, status)
    moves = [r for r in t.get(MOVES, []) if r["sessionId"] == sid]
    ids = {r["id"] for r in moves}
    sets = [s for s in t.get(SETS, []) if s["sessionExerciseId"] in ids]
    return remove([session, *moves, *sets])


def active_move(t, mid):
    move = find(t, MOVES, mid)
    session_with_status(t, move["sessionId"], "active")
    return move


def active_set(t, set_id):
    entry = find(t, SETS, set_id)
    active_move(t, entry["sessionExerciseId"])
    return entry


def append_set(t, mid):
    move = active_move(t, mid)
    siblings = [s for s in t.get(SETS, []) if s["sessionExerciseId"] == mid]
    number = max((s["setNumber"] for s in siblings), default=0) + 1
    return new_set(t, move, number, siblings[0]["weightUnit"] if siblings else "lb")
