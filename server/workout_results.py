"""Read models corresponding to SessionGridRow and ExerciseHistoryService."""

from collections import Counter, defaultdict
from datetime import UTC, datetime

from workout_rows import BUSY, MOVES, SESSIONS, SETS, find, live, now_ms

KG_PER_LB = 0.45359237


def summary(session):
    end = session.get("completedAt") or (
        now_ms() if session["status"] == "active" else None
    )
    return dict(
        session,
        durationSeconds=(
            (end - session["startedAt"]) // 1000
            if end and end > session["startedAt"]
            else None
        ),
    )


def performances(t):
    workouts = {s["id"]: s for s in live(t, SESSIONS, status="completed")}
    sets = defaultdict(list)
    for s in live(t, SETS, status="completed"):
        if s.get("completedAt") is not None:
            sets[s["sessionExerciseId"]].append(s)
    for m in live(t, MOVES):
        if m["sessionId"] in workouts and m["id"] in sets:
            yield (
                workouts[m["sessionId"]],
                m,
                sorted(sets[m["id"]], key=lambda s: s["setNumber"]),
            )


def history(t, name):
    rows = [
        (w, m, s)
        for w, m, sets in performances(t)
        if m["displayName"].lower() == name.lower()
        for s in sets
    ]
    rows.sort(
        key=lambda v: (
            -v[0]["startedAt"],
            v[0]["id"],
            v[2]["setNumber"],
            v[1]["sortIndex"],
            v[1]["id"],
            v[2]["id"],
        )
    )
    sessions = {}
    heaviest = best = best_set = None
    for w, m, s in rows:
        session = sessions.setdefault(
            w["id"],
            {"session": summary(w), "sets": [], "bestEstimatedOneRepMaxLb": None},
        )
        session["sets"].append(s)
        if s.get("weight") is None:
            continue
        lbs = s["weight"] / (KG_PER_LB if s["weightUnit"] == "kg" else 1)
        if heaviest is None or lbs > heaviest:
            heaviest = lbs
        if (s.get("reps") or 0) > 0:
            estimated = lbs * (1 + s["reps"] / 30)
            session["bestEstimatedOneRepMaxLb"] = max(
                estimated, session["bestEstimatedOneRepMaxLb"] or 0
            )
            if best is None or estimated > best:
                best, best_set = estimated, s
    return {
        "sessions": list(sessions.values()),
        "sessionCount": len(sessions),
        "lastPerformed": rows[0][0]["startedAt"] if rows else None,
        "heaviestLb": heaviest,
        "bestEstimatedOneRepMaxLb": best,
        "bestSet": best_set,
    }


def busy_times(t, name):
    reports = sorted(
        (r for r in live(t, BUSY) if r["exerciseName"].lower() == name.lower()),
        key=lambda r: (-r["reportedAt"], r["id"]),
    )
    counts = Counter()
    for r in reports:
        gym = datetime.fromtimestamp(
            r["reportedAt"] / 1000 + r["utcOffsetMinutes"] * 60, UTC
        )
        counts[(gym.isoweekday(), gym.hour)] += 1
    return {
        "reports": reports,
        "times": [
            {"weekday": day, "hour": hour, "count": count}
            for (day, hour), count in sorted(
                counts.items(), key=lambda p: (-p[1], p[0])
            )
        ],
    }


def next_set(rows, after):
    cells = [(r["exercise"], s) for r in rows for s in r["sets"]]
    done = [
        p
        for p in cells
        if p[1]["status"] == "completed" and p[1].get("completedAt") is not None
    ]
    anchor = next((p for p in cells if p[1]["id"] == after), None)
    if not anchor and done:
        anchor = max(
            done,
            key=lambda p: (p[1]["completedAt"], -p[1]["setNumber"], -p[0]["sortIndex"]),
        )
    pending = [
        p
        for p in cells
        if p[1]["status"] == "pending" and p[1].get("completedAt") is None
    ]
    if anchor:
        move, entry = anchor
        group = move.get("supersetGroup")
        block = [
            r["exercise"]
            for r in rows
            if r["exercise"] == move
            or (group and r["exercise"].get("supersetGroup") == group)
        ]
        in_block = sorted(
            (p for p in pending if p[0] in block),
            key=lambda p: (p[1]["setNumber"], p[0]["sortIndex"]),
        )
        if not in_block:
            pending = [p for p in pending if p[0]["sortIndex"] > block[-1]["sortIndex"]]
        elif group:
            same = [p for p in in_block if p[1]["setNumber"] == entry["setNumber"]]
            pending = (
                [p for p in same if p[0]["sortIndex"] > move["sortIndex"]]
                or same
                or [p for p in in_block if p[1]["setNumber"] > entry["setNumber"]]
                or in_block
            )
        else:
            pending = in_block
    if not pending:
        return None
    m, s = pending[0]
    return {
        "sessionExerciseId": m["id"],
        "displayName": m["displayName"],
        "setId": s["id"],
        "setNumber": s["setNumber"],
        "orderLabel": m["orderLabel"],
    }


def grid_row(move, sets, previous):
    source = move.get("sourceTemplateExerciseId")
    same_row = lambda m: (
        source is not None and m.get("sourceTemplateExerciseId") == source
    )
    matches = [
        p
        for p in previous
        if same_row(p[1]) or p[1]["displayName"].lower() == move["displayName"].lower()
    ]
    matches.sort(
        key=lambda p: (
            -p[0]["completedAt"],
            -p[0]["startedAt"],
            not same_row(p[1]),
            p[1]["id"],
        )
    )
    old, prior, working = matches[0] if matches else (None, {}, [])
    numbered = {s["setNumber"]: s for s in working}
    ceiling = move.get("repMax")
    planned = prior.get("plannedSets", 0)
    metrics = ("leftReps", "rightReps") if move["isUnilateral"] else ("reps",)
    ready = bool(
        ceiling
        and 0 < planned <= len(numbered)
        and all(
            (numbered.get(n, {}).get(k) or 0) >= ceiling
            for k in metrics
            for n in range(1, planned + 1)
        )
    )
    first = numbered.get(1)
    plates = None
    if (
        first
        and first.get("weight") is not None
        and move.get("uses45LbBarbell")
        and move["loadKind"] == prior["loadKind"] == "externalWeight"
        and (
            prior.get("uses45LbBarbell") == True
            or (prior.get("uses45LbBarbell") is None and same_row(prior))
        )
    ):
        bar = 45 * (KG_PER_LB if first["weightUnit"] == "kg" else 1)
        if first["weight"] >= bar:
            plates = {
                "barWeight": bar,
                "perSide": (first["weight"] - bar) / 2,
                "unit": first["weightUnit"],
            }
    timed = move["loadKind"] == "timeOnly" or (
        move.get("durationMinSeconds") is not None and move.get("repMin") is None
    )
    prefill = {}
    earlier = None
    seconds = move.get("durationMinSeconds")
    for s in sets:
        ref = (
            earlier
            or numbered.get(s["setNumber"])
            or (working[-1] if working else None)
        )
        weight = s.get("weight")
        if weight is None and ref and ref.get("weight") is not None:
            weight = ref["weight"]
            if (
                move["loadKind"] != "machineSetting"
                and ref["weightUnit"] != s["weightUnit"]
            ):
                weight = round(
                    weight * (KG_PER_LB if s["weightUnit"] == "kg" else 1 / KG_PER_LB),
                    2,
                )
        prefill[s["id"]] = {
            "weight": weight,
            "seconds": (s.get("reps") if s.get("reps") is not None else seconds)
            if timed
            else None,
        }
        if s.get("weight") is not None:
            earlier = s
        if s["status"] == "completed" and s.get("reps") is not None:
            seconds = s["reps"]
    return {
        "exercise": move,
        "sets": sets,
        "prefill": prefill,
        "readyToProgress": ready,
        "previousFirstSetBarbellLoad": plates,
        "durationBased": timed,
        "previous": {
            "exercise": prior,
            "sets": working,
            "workoutStartedAt": old["startedAt"],
        }
        if old
        else None,
    }


def grid(t, sid, after=None):
    session = find(t, SESSIONS, sid)
    previous = [
        p
        for p in performances(t)
        if p[0]["id"] != sid
        and p[0].get("completedAt") is not None
        and p[0]["completedAt"] <= session["startedAt"]
    ]
    sets = defaultdict(list)
    for s in live(t, SETS):
        sets[s["sessionExerciseId"]].append(s)
    rows = [
        grid_row(m, sorted(sets[m["id"]], key=lambda s: s["setNumber"]), previous)
        for m in sorted(live(t, MOVES, sessionId=sid), key=lambda m: m["sortIndex"])
    ]
    entries = [s for row in rows for s in row["sets"]]
    return {
        "session": summary(session),
        "rows": rows,
        "total": len(entries),
        "completed": sum(s["status"] == "completed" for s in entries),
        "skipped": sum(s["status"] == "skipped" for s in entries),
        "nextSet": next_set(rows, after) if session["status"] == "active" else None,
    }
