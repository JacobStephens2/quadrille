"""Score the coach on the logs users share, and print totals only.

Run on the host, from the repository root, with the service's environment:

    set -a; . server/.env; set +a
    <venv>/bin/python server/score_shared_logs.py              # tuning group
    <venv>/bin/python server/score_shared_logs.py --held-back  # final check

Only workouts from before the coach are scored: once it fills in a set, people
tend to accept it, which would flatter it. About half of the people are held
back. Never tune on them, and score them once per new version of the coach.

Logs are written to a private temporary directory for the scoring run and
removed with it. Nothing about one person is printed.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import uuid
from datetime import date, timedelta
from pathlib import Path

MIN_PEOPLE = 5  # Fewer would come close to describing one person.
MIN_WARM_SETS = 20
KG_IN_LB = 2.20462


def held_back(share_id: str) -> bool:
    """A fixed, even split. The id is random, so its last bit is too."""
    return uuid.UUID(share_id).int & 1 == 1


def to_person(share_id: str, log: dict) -> dict:
    """The scorer's format, with day counts written as made-up dates."""
    days: dict[int, dict] = {}
    units: dict[str, str] = {}
    for workout in log["workouts"]:
        if not workout["beforeCoach"]:
            continue
        for exercise in workout["exercises"]:
            name = exercise["name"]
            sets = []
            for s in exercise["sets"]:
                reps = s["r"]
                if reps is None:
                    sides = [x for x in (s["left"], s["right"]) if x is not None]
                    reps = min(sides) if sides else None
                if not reps:
                    continue  # Timed sets have no reps to suggest.
                weight = s["w"]
                if weight is not None:
                    unit = units.setdefault(name, s["unit"])
                    if s["unit"] != unit:
                        weight *= KG_IN_LB if unit == "lb" else 1 / KG_IN_LB
                        weight = round(weight, 2)
                sets.append({"w": weight, "r": reps, "rpe": s["rpe"]})
            if not sets:
                continue
            day = days.setdefault(workout["day"], {})
            if name in day:
                day[name]["sets"] += sets
            else:
                day[name] = {
                    "name": name,
                    "sets": sets,
                    "repMin": exercise["repMin"],
                    "repMax": exercise["repMax"],
                    "assisted": exercise["loadKind"] == "assistedBodyweight",
                }
    start = date(2000, 1, 1)
    return {
        "person": share_id,
        "days": [
            {
                "date": (start + timedelta(days=n)).isoformat(),
                "exercises": list(exercises.values()),
            }
            for n, exercises in sorted(days.items())
        ],
    }


def _key(s: dict) -> tuple[float, int]:
    return round(float(s["w"] or 0), 2), int(s["r"])


def score(people: list[dict], predictions: dict) -> list[dict]:
    """Per person: sets, and exact hits for the coach and for copying.

    Copying means the same set as last time for the first set, then the set
    just done. Only exercises done on two earlier days count.
    """
    results = []
    for person in people:
        total = dict.fromkeys(("sets", "coach", "coach3", "copy", "copy3"), 0)
        history: dict[str, list[list[tuple]]] = {}
        for day in person["days"]:
            for exercise in day["exercises"]:
                name = exercise["name"]
                done = [_key(s) for s in exercise["sets"]]
                earlier = history.setdefault(name, [])
                if len(earlier) >= 2:
                    for i, actual in enumerate(done):
                        same_set = [d[min(i, len(d) - 1)] for d in reversed(earlier)]
                        copies = done[i - 1 : i] if i else []
                        copies = list(dict.fromkeys(copies + same_set))[:3]
                        offered = [
                            (round(float(w or 0), 2), int(r))
                            for w, r in predictions.get(
                                (person["person"], day["date"], name, i + 1), []
                            )[:3]
                        ]
                        total["sets"] += 1
                        total["coach"] += offered[:1] == [actual]
                        total["coach3"] += actual in offered
                        total["copy"] += copies[0] == actual
                        total["copy3"] += actual in copies
                earlier.append(done)
        if total["sets"] >= MIN_WARM_SETS:
            results.append(total)
    return results


def report(results: list[dict]) -> str:
    if len(results) < MIN_PEOPLE:
        return (
            f"Not enough yet: {len(results)} people have enough logged sets, "
            f"and a score needs {MIN_PEOPLE}."
        )
    sets = sum(r["sets"] for r in results)

    def share(key: str) -> str:
        return f"{100 * sum(r[key] for r in results) / sets:.1f}%"

    ahead = sum(r["coach"] > r["copy"] for r in results)
    tied = sum(r["coach"] == r["copy"] for r in results)
    return "\n".join(
        (
            f"{len(results)} people, {sets:,} sets",
            f"First suggestion exactly right: {share('coach')} "
            f"(copying last time {share('copy')}, goal 50%)",
            f"Right in one of three:          {share('coach3')} "
            f"(copying {share('copy3')}, goal 75%)",
            f"Beats copying for {ahead} of {len(results)}, {tied} tied (goal 9 in 10)",
        )
    )


def predict(people: list[dict]) -> dict:
    """Asks the app's own engine, exactly as the app would."""
    root = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="quadrille-shared-") as directory:
        logs, out = Path(directory, "logs.jsonl"), Path(directory, "out.jsonl")
        logs.write_text("".join(json.dumps(p) + "\n" for p in people), "utf8")
        subprocess.run(
            ["dart", "run", "tool/score_next_set.dart", str(logs), str(out)],
            cwd=root,
            check=True,
        )
        rows = map(json.loads, out.read_text("utf8").splitlines())
        return {
            (r["person"], r["date"], r["exercise"], r["set"]): r["s"] for r in rows
        }


def main() -> None:
    parser = argparse.ArgumentParser(description="Score the coach on shared logs.")
    parser.add_argument("--held-back", action="store_true")
    arguments = parser.parse_args()

    import psycopg2

    connection = psycopg2.connect(os.environ["QUADRILLE_SYNC_DB"])
    try:
        with connection.cursor() as cur:
            cur.execute("SELECT share_id::text, log FROM shared_workout_logs")
            rows = cur.fetchall()
    finally:
        connection.close()

    chosen = [r for r in rows if held_back(r[0]) == arguments.held_back]
    group = "held-back" if arguments.held_back else "tuning"
    print(f"{len(rows)} people share their log, {len(chosen)} in the {group} group.")
    if len(chosen) < MIN_PEOPLE:
        sys.exit(f"A score needs at least {MIN_PEOPLE}.")
    people = [to_person(share_id, log) for share_id, log in chosen]
    print(report(score(people, predict(people))))


if __name__ == "__main__":
    main()
