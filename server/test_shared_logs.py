"""Sharing a workout log: consent, isolation, deletion and scoring.

The rules live in SQL, so the route tests run against a throwaway Postgres
cluster. They skip when no Postgres server binaries are installed.
"""
import copy
import importlib
import os
import unittest
import uuid
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

import score_shared_logs
import test_push_subscription_owner as postgres
from test_push_subscription_owner import auth, db

shared_logs = importlib.import_module("shared_logs")
sync_user = importlib.import_module("sync_user")

CONSENT = {"version": 1, "adult": True}


def make_set(n=1, w=135, r=5, **more):
    return {"n": n, "w": w, "unit": "lb", "r": r, "left": None, "right": None,
            "rpe": None, "at": n * 60, **more}


def workout(day=0, sets=None, before=True, name="Bench Press", **more):
    return {"day": day, "minutes": 45, "beforeCoach": before, "exercises": [{
        "name": name, "category": "push", "loadKind": "externalWeight",
        "unilateral": False, "plannedSets": 3, "repMin": 5, "repMax": 8,
        "holdMin": None, "holdMax": None, "rest": 120, "superset": None,
        "sets": [make_set()] if sets is None else sets, **more}]}


def log(*workouts):
    return {"version": 1, "workouts": list(workouts)}


class SharedLogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        postgres.SubscriptionOwnerTest.setUpClass.__func__(cls)

    def setUp(self):
        with db.db_cursor(commit=True) as cur:
            cur.execute("TRUNCATE users, rate_limit_events CASCADE")
        self.a = postgres.SubscriptionOwnerTest._account("a@example.test")
        self.b = postgres.SubscriptionOwnerTest._account("b@example.test")
        self.verified = True
        self.app = FastAPI()
        self.app.include_router(shared_logs.router)
        self.app.include_router(sync_user.router)
        self.client = TestClient(self.app)
        self.addCleanup(self.client.close)
        self.switch(True)
        self.as_user(self.a)

    def switch(self, on):
        env = patch.dict(os.environ, {"QUADRILLE_LOG_SHARING": "on" if on else ""})
        env.start()
        self.addCleanup(env.stop)

    def as_user(self, account):
        user = {"user_id": account, "email": "x", "email_verified": self.verified}
        for dependency in (auth.current_user, auth.current_user_mutating):
            self.app.dependency_overrides[dependency] = lambda: user

    def put(self, shared=None, consent=CONSENT, **headers):
        return self.client.put(
            "/research/log", headers=headers,
            json={"consent": consent, "log": shared or log(workout())})

    def stored(self):
        with db.db_cursor() as cur:
            cur.execute("SELECT user_id::text, log FROM shared_workout_logs")
            return dict(cur.fetchall())

    def test_starts_only_with_consent_and_refreshes_without(self):
        self.assertFalse(self.put(consent=None).json()["sharing"])
        self.assertEqual(self.stored(), {})
        first = self.put().json()
        self.assertTrue(first["sharing"])
        self.assertEqual(first["workouts"], 1)
        again = self.put(log(workout(), workout(2)), consent=None).json()
        self.assertEqual(again["workouts"], 2)
        self.assertEqual(again["sharedAt"], first["sharedAt"])
        self.assertEqual(self.client.get("/research/log").json(), again)

    def test_refresh_after_stopping_stores_nothing(self):
        self.put()
        self.assertFalse(self.client.delete("/research/log").json()["sharing"])
        self.assertFalse(self.put(consent=None).json()["sharing"])
        self.assertEqual(self.stored(), {})
        self.assertEqual(self.client.delete("/research/log").status_code, 200)

    def test_adults_only(self):
        for adult in (False, "true", None):
            answer = self.put(consent={"version": 1, "adult": adult})
            self.assertIn(answer.status_code, (403, 422))
        self.assertEqual(self.stored(), {})

    def test_switched_off_collects_nothing_but_can_stop(self):
        self.put()
        before = self.stored()
        self.switch(False)
        self.assertFalse(self.client.get("/research/log").json()["available"])
        self.assertEqual(self.put().status_code, 503)
        self.assertEqual(self.put(log(workout(), workout(1)), None).status_code, 200)
        self.assertEqual(self.stored(), before)
        self.assertEqual(self.client.delete("/research/log").status_code, 200)
        self.assertEqual(self.stored(), {})

    def test_accounts_are_separate(self):
        self.put()
        self.as_user(self.b)
        self.assertFalse(self.client.get("/research/log").json()["sharing"])
        self.put(log(workout(), workout(1)))
        self.client.delete("/research/log")
        self.assertEqual(self.stored(), {self.a: log(workout())})

    def test_wrong_account_and_unverified_are_refused(self):
        wrong = {"X-Quadrille-Expected-Account": self.b}
        self.assertEqual(self.put(**wrong).status_code, 409)
        self.assertEqual(
            self.client.get("/research/log", headers=wrong).status_code, 409)
        self.assertEqual(
            self.client.delete("/research/log", headers=wrong).status_code, 409)
        self.verified = False
        self.as_user(self.a)
        self.assertEqual(self.put().status_code, 403)
        self.assertEqual(self.stored(), {})

    def test_unknown_fields_are_refused_at_every_level(self):
        for path in ((), ("workouts", 0), ("workouts", 0, "exercises", 0),
                     ("workouts", 0, "exercises", 0, "sets", 0)):
            with self.subTest(path=path):
                shared = copy.deepcopy(log(workout()))
                level = shared
                for step in path:
                    level = level[step]
                level["notes"] = "sore knee"
                self.assertEqual(self.put(shared).status_code, 422)
        self.assertEqual(self.stored(), {})

    def test_limits(self):
        self.assertEqual(
            self.put(log(workout(name="x" * 81))).status_code, 422)
        self.assertEqual(
            self.put(log(workout(sets=[make_set()] * 61))).status_code, 422)
        with patch.object(shared_logs, "MAX_SETS", 1):
            self.assertEqual(
                self.put(log(workout(), workout(1))).status_code, 413)
        self.assertEqual(self.stored(), {})
        codes = [self.put().status_code for _ in range(31)]
        self.assertEqual(codes[29:], [200, 429])

    def test_empty_refresh_keeps_the_log(self):
        self.put()
        self.put(log(), consent=None)
        self.assertEqual(self.stored(), {self.a: log(workout())})

    def test_export_includes_and_account_deletion_removes_the_log(self):
        self.put()
        self.assertEqual(
            self.client.get("/account/export").json()["sharedLog"], log(workout()))
        self.client.delete("/account")
        self.assertEqual(self.stored(), {})


class ScoreSharedLogsTest(unittest.TestCase):
    def test_conversion_leaves_out_coached_and_timed_sets_and_joins_units(self):
        person = score_shared_logs.to_person("p", log(
            workout(0),
            workout(3, [make_set(w=60, unit="kg"), make_set(2, r=None),
                        make_set(3, r=None, left=9, right=8)]),
            workout(5, before=False),
        ))
        self.assertEqual([d["date"] for d in person["days"]],
                         ["2000-01-01", "2000-01-04"])
        exercise = person["days"][1]["exercises"][0]
        self.assertEqual([(s["w"], s["r"]) for s in exercise["sets"]],
                         [(132.28, 5), (135, 8)])
        self.assertEqual((exercise["repMin"], exercise["assisted"]), (5, False))

    def test_scores_coach_and_copying(self):
        day = lambda n, r: workout(n, [make_set(i, r=r) for i in range(1, 11)])
        person = score_shared_logs.to_person(
            "p", log(day(0, 5), day(1, 5), day(2, 5), day(3, 6)))
        dates = ("2000-01-03", "2000-01-04")
        predictions = {("p", d, "Bench Press", n): [[135, 6], [135, 5]]
                       for d in dates for n in range(1, 11)}
        self.assertEqual(
            score_shared_logs.score([person], predictions),
            [{"sets": 20, "coach": 10, "coach3": 20, "copy": 19, "copy3": 19}])

    def test_too_few_people_gives_no_score(self):
        row = {"sets": 20, "coach": 9, "coach3": 9, "copy": 8, "copy3": 9}
        self.assertNotIn("%", score_shared_logs.report([row] * 4))
        self.assertIn("45.0%", score_shared_logs.report([row] * 5))

    def test_split_is_fixed_and_about_even(self):
        ids = [str(uuid.uuid4()) for _ in range(1000)]
        held = sum(map(score_shared_logs.held_back, ids))
        self.assertTrue(400 < held < 600)


if __name__ == "__main__":
    unittest.main()
