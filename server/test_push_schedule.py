"""POST /push/schedule refuses a session that is not the checked account.

The comparison is the one GET and PUT /sync already make: a present
X-Quadrille-Expected-Account that is not the session user is HTTP 409,
before the schedule is armed or its sequence is consumed. A missing header
remains a legacy client.
"""
import importlib
import os
import unittest
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

ENV = {
    "QUADRILLE_SYNC_DB": "unused-in-route-tests",
    "VAPID_PUBLIC_KEY": "test-public",
    "VAPID_PRIVATE_PEM": "test-private",
}

with patch.dict(os.environ, ENV):
    with patch("psycopg2.pool.ThreadedConnectionPool"):
        auth = importlib.import_module("auth")
        push = importlib.import_module("push")

# Far enough ahead that the armed task does not fire during the test.
_FUTURE_MS = 9_999_999_999_000
_BODY = {"timestamp": _FUTURE_MS, "title": "Rest complete", "body": "Next: Bench"}


class ScheduleAccountTest(unittest.TestCase):
    def setUp(self):
        push.VAPID_PUBLIC_KEY = "test-public"
        push.VAPID_PRIVATE_PEM = "test-private"
        self._clear_schedule_state()
        self.app = FastAPI()
        self.app.include_router(push.router)
        self.user = {"user_id": "account-a", "email_verified": True, "auth_via": "bearer"}
        self.app.dependency_overrides[auth.current_user] = lambda: self.user
        self.client = TestClient(self.app)
        self.addCleanup(self.client.close)
        self.addCleanup(self._clear_schedule_state)

    def _clear_schedule_state(self):
        for task in list(push._scheduled.values()):
            if not task.done():
                task.cancel()
        push._scheduled.clear()
        push._push_seq.clear()

    def post(self, expected, seq="1"):
        headers = {"X-Quadrille-Push-Seq": seq}
        if expected is not None:
            headers["X-Quadrille-Expected-Account"] = expected
        return self.client.post("/push/schedule", headers=headers, json=_BODY)

    def test_mismatch_refuses_before_arming_or_consuming_the_sequence(self):
        result = self.post("account-b", seq="5")

        self.assertEqual(result.status_code, 409)
        self.assertEqual(result.json()["detail"], "Account changed. Please try again.")
        self.assertEqual(push._scheduled, {})
        self.assertEqual(push._push_seq, {})

        followed = self.post("account-a", seq="1")
        self.assertEqual(followed.status_code, 200)
        self.assertEqual(followed.json()["ok"], True)
        self.assertNotIn("ignored", followed.json())
        self.assertIn("account-a", push._scheduled)

    def test_matching_and_legacy_requests_schedule_the_session_account(self):
        for expected in ("account-a", None):
            with self.subTest(expected=expected):
                self._clear_schedule_state()
                result = self.post(expected)
                self.assertEqual(result.status_code, 200)
                self.assertEqual(result.json()["ok"], True)
                self.assertNotIn("ignored", result.json())
                self.assertEqual(set(push._scheduled), {"account-a"})


if __name__ == "__main__":
    unittest.main()
