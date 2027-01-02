"""Versioned agent API. Every mutation targets one authenticated snapshot."""

import re
from functools import lru_cache
from pathlib import Path
from typing import Annotated, Literal

import workout_responses as out
import workout_rows as rows
from fastapi import APIRouter, HTTPException, Query
from fastapi.openapi.utils import get_openapi
from fastapi.responses import PlainTextResponse
from pydantic import BaseModel, ConfigDict, Field, model_validator
from workout_responses import WorkoutResponse
from workout_results import busy_times, grid, history, summary
from workout_store import Read, Write

router = APIRouter(
    prefix="/workouts/v1",
    tags=["Workouts"],
    responses={
        401: {"description": "Missing, expired or revoked API token"},
        403: {"description": "Insufficient workout access"},
        404: {"description": "Record not found for this owner"},
        409: {
            "description": "Stale cloud revision, incompatible workout state or reused request ID"
        },
    },
)


@router.get("/openapi.json", include_in_schema=False)
@lru_cache(maxsize=1)
def workout_schema():
    return get_openapi(
        title="Quadrille workout API",
        version="1.0.0",
        servers=[{"url": "/api"}],
        routes=router.routes,
    )


@router.get("/guide", response_class=PlainTextResponse, include_in_schema=False)
def workout_guide():
    return Path(__file__).with_name("AGENT_GUIDE.md").read_text(encoding="utf-8")


Name = Annotated[str, Field(min_length=1, max_length=255)]
Notes = Annotated[str, Field(max_length=16000)]
Count = Annotated[int, Field(ge=0, le=86400)]
Kind = Literal[
    "externalWeight",
    "bodyweight",
    "assistedBodyweight",
    "machineSetting",
    "timeOnly",
    "none",
]


class Input(BaseModel):
    model_config = ConfigDict(
        extra="forbid", str_strip_whitespace=True, allow_inf_nan=False, strict=True
    )


class Named(Input):
    name: Name


class Exercise(Named):
    category: Literal[
        "push", "pull", "legs", "core", "arms", "shoulders", "cardio", "other"
    ] = "other"
    defaultRestSeconds: Count = 120
    loadKind: Kind = "externalWeight"
    isUnilateral: bool = False
    notes: Notes | None = None


class Template(Named):
    dayLabel: Name | None = None
    sortOrder: int = Field(default=0, ge=-1000000, le=1000000)
    notes: Notes | None = None


class TemplateRow(Input):
    displayName: Name
    orderLabel: str = Field(pattern=r"^[0-9]{1,6}[a-zA-Z]?$")
    exerciseId: Name | None = None
    targetSets: int = Field(default=3, ge=1, le=200)
    repMin: Count | None = None
    repMax: Count | None = None
    durationMinSeconds: Count | None = None
    durationMaxSeconds: Count | None = None
    restSeconds: Count = 120
    notes: Notes | None = None
    isUnilateral: bool = False
    loadKind: Kind = "externalWeight"
    uses45LbBarbell: bool = False

    def fields(self, t):
        if self.exerciseId:
            rows.find(t, rows.EXERCISES, self.exerciseId)
        if (
            self.repMin is not None
            and self.repMax is not None
            and self.repMax < self.repMin
        ):
            raise HTTPException(422, "Invalid rep range")
        if (
            self.durationMinSeconds is not None
            and self.durationMaxSeconds is not None
            and self.durationMaxSeconds < self.durationMinSeconds
        ):
            raise HTTPException(422, "Invalid duration range")
        if self.uses45LbBarbell and self.loadKind != "externalWeight":
            raise HTTPException(422, "Barbell requires externalWeight")
        digits, letter = re.fullmatch(
            r"(\d+)([A-Z]?)", self.orderLabel.upper()
        ).groups()
        group = int(digits)
        return dict(
            self.model_dump(),
            sortIndex=group * 100 + (ord(letter) - 64 if letter else 0),
            supersetGroup=str(group) if letter else None,
        )


class Start(Input):
    weightUnit: Literal["lb", "kg"]


class Description(Input):
    description: str = Field(min_length=1, max_length=16000)


class SessionNotes(Input):
    notes: Notes | None


class SetLog(Input):
    status: Literal["completed", "skipped"] = "completed"
    weight: float | None = Field(default=None, ge=0, le=1000000)
    reps: Count | None = None
    seconds: Count | None = None
    leftReps: Count | None = None
    rightReps: Count | None = None
    partials: Count | None = None
    rpe: float | None = Field(default=None, ge=0, le=10)
    repsInReserve: Literal[0, 1, 2, "3+"] | None = None
    notes: Notes | None = None

    @model_validator(mode="after")
    def validate_fields(self):
        if "reps" in self.model_fields_set and "seconds" in self.model_fields_set:
            raise ValueError("Supply either reps or seconds")
        if "rpe" in self.model_fields_set and "repsInReserve" in self.model_fields_set:
            raise ValueError("Supply either rpe or repsInReserve")
        return self


class Report(Input):
    exerciseName: Name
    utcOffsetMinutes: int = Field(
        ge=-840, le=840, description="Gym local time minus UTC in minutes"
    )


def template_list(t):
    return sorted(
        rows.live(t, rows.TEMPLATES), key=lambda r: (r["sortOrder"], r["name"])
    )


@router.get("/today", response_model=WorkoutResponse[out.Today])
def today(store: Read):
    """Start here for the current revision, most recent sessions and available templates."""

    def read(t):
        active = max(
            rows.live(t, rows.SESSIONS, status="active"),
            key=lambda s: s["startedAt"],
            default=None,
        )
        last = min(
            rows.live(t, rows.SESSIONS, status="completed"),
            key=lambda s: (-(s.get("completedAt") or s["startedAt"]), s["id"]),
            default=None,
        )
        return {
            "active": grid(t, active["id"]) if active else None,
            "lastCompleted": summary(last) if last else None,
            "templates": template_list(t),
        }

    return store.run(read)


@router.get("/exercises", response_model=WorkoutResponse[list[out.ExerciseRecord]])
def exercises(store: Read, q: str = ""):
    return store.run(
        lambda t: sorted(
            (
                r
                for r in rows.live(t, rows.EXERCISES)
                if any(q.strip().lower() in r[k].lower() for k in ("name", "category"))
            ),
            key=lambda r: r["name"],
        )
    )


@router.get(
    "/exercises/{exercise_id}", response_model=WorkoutResponse[out.ExerciseRecord]
)
def exercise(store: Read, exercise_id: str):
    return store.run(lambda t: rows.find(t, rows.EXERCISES, exercise_id))


@router.post("/exercises", response_model=WorkoutResponse[out.ExerciseRecord])
def create_exercise(store: Write, body: Exercise):
    return store.run(
        lambda t: rows.insert(t, rows.EXERCISES, archived=False, **body.model_dump())
    )


@router.put(
    "/exercises/{exercise_id}", response_model=WorkoutResponse[out.ExerciseRecord]
)
def edit_exercise(store: Write, exercise_id: str, body: Exercise):
    """Supply name plus changed fields. Existing snapshots keep their original values."""
    return store.run(
        lambda t: rows.edit(
            rows.find(t, rows.EXERCISES, exercise_id),
            **body.model_dump(exclude_unset=True),
        )
    )


@router.delete(
    "/exercises/{exercise_id}", response_model=WorkoutResponse[out.ExerciseRecord]
)
def archive_exercise(store: Write, exercise_id: str):
    return store.run(
        lambda t: rows.edit(rows.find(t, rows.EXERCISES, exercise_id), archived=True),
        destructive=True,
    )


@router.get("/templates", response_model=WorkoutResponse[list[out.TemplateRecord]])
def templates(store: Read):
    return store.run(template_list)


@router.get("/templates/{template_id}", response_model=WorkoutResponse[out.Plan])
def template(store: Read, template_id: str):
    return store.run(
        lambda t: {
            "template": rows.find(t, rows.TEMPLATES, template_id),
            "rows": rows.template_rows(t, template_id),
        }
    )


@router.post("/templates", response_model=WorkoutResponse[out.TemplateRecord])
def create_template(store: Write, body: Template):
    return store.run(
        lambda t: rows.insert(t, rows.TEMPLATES, archived=False, **body.model_dump())
    )


@router.put(
    "/templates/{template_id}", response_model=WorkoutResponse[out.TemplateRecord]
)
def edit_template(store: Write, template_id: str, body: Template):
    return store.run(
        lambda t: rows.edit(
            rows.find(t, rows.TEMPLATES, template_id),
            **body.model_dump(exclude_unset=True),
        )
    )


@router.delete(
    "/templates/{template_id}", response_model=WorkoutResponse[out.TemplateRecord]
)
def archive_template(store: Write, template_id: str):
    return store.run(
        lambda t: rows.edit(rows.find(t, rows.TEMPLATES, template_id), archived=True),
        destructive=True,
    )


@router.post(
    "/templates/{template_id}/duplicate",
    response_model=WorkoutResponse[out.TemplateRecord],
)
def duplicate_template(store: Write, template_id: str, body: Named):
    return store.run(lambda t: rows.duplicate(t, template_id, body.name))


@router.post(
    "/templates/{template_id}/rows", response_model=WorkoutResponse[out.PlanRow]
)
def add_row(store: Write, template_id: str, body: TemplateRow):
    def add(t):
        rows.find(t, rows.TEMPLATES, template_id)
        return rows.insert(t, rows.ROWS, templateId=template_id, **body.fields(t))

    return store.run(add)


@router.put("/template-rows/{row_id}", response_model=WorkoutResponse[out.PlanRow])
def replace_row(store: Write, row_id: str, body: TemplateRow):
    """Replace the exercise plan. Send the complete editable form."""

    def update(t):
        row = rows.find(t, rows.ROWS, row_id)
        rows.find(t, rows.TEMPLATES, row["templateId"])
        return rows.edit(row, **body.fields(t))

    return store.run(update)


@router.delete("/template-rows/{row_id}", response_model=WorkoutResponse[out.Removed])
def remove_row(store: Write, row_id: str):
    return store.run(
        lambda t: rows.remove([rows.find(t, rows.ROWS, row_id)]), destructive=True
    )


@router.post(
    "/templates/{template_id}/start", response_model=WorkoutResponse[out.Session]
)
def start_session(store: Write, template_id: str, body: Start):
    """Snapshot the template and create pending sets in the specified unit."""
    return store.run(lambda t: rows.start(t, template_id, body.weightUnit))


@router.post("/sessions/log", response_model=WorkoutResponse[out.Session])
def log_workout(store: Write, body: Description):
    """Record a completed text-only workout with no measured duration."""
    return store.run(
        lambda t: rows.insert(
            t,
            rows.SESSIONS,
            name=body.description.splitlines()[0].rstrip(),
            templateId=None,
            status="completed",
            startedAt=rows.now_ms(),
            completedAt=None,
            generalNotes=body.description,
        )
    )


@router.get("/sessions", response_model=WorkoutResponse[list[out.Summary]])
def sessions(store: Read, status: Literal["active", "completed"] = "completed"):
    return store.run(
        lambda t: sorted(
            map(summary, rows.live(t, rows.SESSIONS, status=status)),
            key=lambda s: s["startedAt"],
            reverse=True,
        )
    )


@router.get("/sessions/{session_id}", response_model=WorkoutResponse[out.Grid])
def session_grid(store: Read, session_id: str):
    """Resume or inspect a session, including previous performance, progression and next set."""
    return store.run(lambda t: grid(t, session_id))


@router.put("/sessions/{session_id}/notes", response_model=WorkoutResponse[out.Session])
def session_notes(store: Write, session_id: str, body: SessionNotes):
    return store.run(
        lambda t: rows.edit(
            rows.find(t, rows.SESSIONS, session_id), generalNotes=body.notes or None
        )
    )


@router.post(
    "/sessions/{session_id}/finish", response_model=WorkoutResponse[out.Session]
)
def finish(store: Write, session_id: str):
    return store.run(
        lambda t: rows.edit(
            rows.session_with_status(t, session_id, "active"),
            status="completed",
            completedAt=rows.now_ms(),
        )
    )


@router.delete(
    "/sessions/{session_id}/discard", response_model=WorkoutResponse[out.Removed]
)
def discard(store: Write, session_id: str):
    return store.run(
        lambda t: rows.delete_session(t, session_id, "active"), destructive=True
    )


@router.delete("/sessions/{session_id}", response_model=WorkoutResponse[out.Removed])
def delete_history(store: Write, session_id: str):
    return store.run(
        lambda t: rows.delete_session(t, session_id, "completed"), destructive=True
    )


@router.post(
    "/session-exercises/{move_id}/sets", response_model=WorkoutResponse[out.SetEntry]
)
def add_set(store: Write, move_id: str):
    return store.run(lambda t: rows.append_set(t, move_id))


@router.put("/sets/{set_id}", response_model=WorkoutResponse[out.LoggedSet])
def save_set(store: Write, set_id: str, body: SetLog):
    """Log, correct or skip a set. Weight uses the set's saved unit. Omitted measurements survive."""

    def log(t):
        entry = rows.active_set(t, set_id)
        move = rows.find(t, rows.MOVES, entry["sessionExerciseId"])
        values = body.model_dump(exclude_unset=True)
        if "seconds" in values:
            if move["loadKind"] != "timeOnly" and (
                move.get("durationMinSeconds") is None or move.get("repMin") is not None
            ):
                raise HTTPException(422, "Seconds require a timed exercise")
            values["reps"] = values.pop("seconds")
        if "repsInReserve" in values:
            values["rpe"] = {0: 10, 1: 9, 2: 8, "3+": 7, None: None}[
                values.pop("repsInReserve")
            ]
        values.update(
            status=body.status,
            completedAt=rows.now_ms() if body.status == "completed" else None,
        )
        rows.edit(entry, **values)
        return {
            "set": entry,
            "nextSet": grid(t, move["sessionId"], set_id)["nextSet"],
            "restSeconds": move["plannedRestSeconds"]
            if body.status == "completed"
            else None,
        }

    return store.run(log)


@router.delete("/sets/{set_id}", response_model=WorkoutResponse[out.Removed])
def remove_set(store: Write, set_id: str):
    return store.run(
        lambda t: rows.remove([rows.active_set(t, set_id)]), destructive=True
    )


@router.get("/exercise-history", response_model=WorkoutResponse[out.History])
def personal_records(store: Read, name: str = Query(min_length=1)):
    """Completed sets by display name and estimated one-rep maximum in pounds."""
    return store.run(lambda t: history(t, name.strip()))


@router.get("/equipment", response_model=WorkoutResponse[out.Equipment])
def equipment(store: Read, name: str = Query(min_length=1)):
    return store.run(lambda t: busy_times(t, name.strip()))


@router.post("/equipment", response_model=WorkoutResponse[out.BusyReport])
def report_busy(store: Write, body: Report):
    return store.run(
        lambda t: rows.insert(
            t, rows.BUSY, reportedAt=rows.now_ms(), **body.model_dump()
        )
    )


@router.delete("/equipment/{report_id}", response_model=WorkoutResponse[out.Removed])
def undo_report(store: Write, report_id: str):
    return store.run(
        lambda t: rows.remove([rows.find(t, rows.BUSY, report_id)]), destructive=True
    )
