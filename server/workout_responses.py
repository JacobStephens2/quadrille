"""Agent-facing OpenAPI results. Keep additional synced fields on each row."""

from typing import Generic, Literal, TypeVar

from pydantic import BaseModel, ConfigDict, Field

Result = TypeVar("Result")
Unit = Literal["lb", "kg"]


class WorkoutResponse(BaseModel, Generic[Result]):
    revision: int = Field(
        description="Cloud revision. Pass this value to the next write."
    )
    updatedAt: str | None = Field(
        description="ISO 8601 cloud update time, or null before the first upload."
    )
    result: Result


class Record(BaseModel):
    model_config = ConfigDict(extra="allow")
    id: str = Field(description="Opaque ID. Use this value in paths and references.")


class ExerciseRecord(Record):
    name: str
    category: str
    defaultRestSeconds: int
    loadKind: str
    isUnilateral: bool
    archived: bool


class TemplateRecord(Record):
    name: str
    sortOrder: int
    archived: bool


class PlanRow(Record):
    templateId: str
    displayName: str
    orderLabel: str
    targetSets: int
    restSeconds: int
    loadKind: str


class Plan(BaseModel):
    template: TemplateRecord
    rows: list[PlanRow]


class Session(Record):
    name: str
    status: str
    startedAt: int
    completedAt: int | None = None
    generalNotes: str | None = None


class Summary(Session):
    durationSeconds: int | None


class SessionExercise(Record):
    sessionId: str
    displayName: str
    orderLabel: str
    plannedSets: int
    plannedRestSeconds: int
    loadKind: str
    isUnilateral: bool


class SetEntry(Record):
    sessionExerciseId: str
    setNumber: int
    status: str
    weightUnit: Unit
    weight: float | None = None
    reps: int | None = Field(default=None, description="Seconds for timed sets.")
    leftReps: int | None = None
    rightReps: int | None = None
    partials: int | None = None
    rpe: float | None = None
    notes: str | None = None


class NextSet(BaseModel):
    sessionExerciseId: str
    displayName: str
    orderLabel: str
    setId: str
    setNumber: int


class LoggedSet(BaseModel):
    set: SetEntry
    nextSet: NextSet | None
    restSeconds: int | None


class Previous(BaseModel):
    exercise: SessionExercise
    sets: list[SetEntry]
    workoutStartedAt: int


class BarbellLoad(BaseModel):
    barWeight: float
    perSide: float
    unit: Unit


class StartingValues(BaseModel):
    weight: float | None
    seconds: int | None


class GridRow(BaseModel):
    exercise: SessionExercise
    sets: list[SetEntry]
    prefill: dict[str, StartingValues] = Field(
        description="Suggested inputs keyed by set ID."
    )
    readyToProgress: bool
    durationBased: bool
    previousFirstSetBarbellLoad: BarbellLoad | None
    previous: Previous | None


class Grid(BaseModel):
    session: Summary
    rows: list[GridRow]
    total: int
    completed: int
    skipped: int
    nextSet: NextSet | None


class Today(BaseModel):
    active: Grid | None
    lastCompleted: Summary | None
    templates: list[TemplateRecord]


class Performance(BaseModel):
    session: Summary
    sets: list[SetEntry]
    bestEstimatedOneRepMaxLb: float | None


class History(BaseModel):
    sessions: list[Performance]
    sessionCount: int
    lastPerformed: int | None
    heaviestLb: float | None
    bestEstimatedOneRepMaxLb: float | None
    bestSet: SetEntry | None


class BusyReport(Record):
    exerciseName: str
    reportedAt: int
    utcOffsetMinutes: int


class BusyTime(BaseModel):
    weekday: int = Field(description="Monday = 1 through Sunday = 7, gym local time.")
    hour: int
    count: int


class Equipment(BaseModel):
    reports: list[BusyReport]
    times: list[BusyTime]


class Removed(BaseModel):
    removed: str
