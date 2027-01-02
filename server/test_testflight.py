"""Exercise the public invite form with disposable Postgres and no real email."""
import os
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient

from test_push_subscription_owner import PostgresTest, db

import testflight


class InviteRequestTest(PostgresTest):
    def setUp(self):
        with db.db_cursor(commit=True) as cur:
            cur.execute("TRUNCATE testflight_requests, rate_limit_events")
        app = FastAPI()
        app.include_router(testflight.router)
        self.client = TestClient(app, headers={"Origin": "https://quadrille.app"})
        self.addCleanup(self.client.close)
        self.enterContext(patch.object(testflight, "BASE_URL", "https://quadrille.app"))
        self.enterContext(patch.dict(os.environ, QUADRILLE_TESTFLIGHT_INBOX="owner@example.org"))
        self.send = self.enterContext(patch("mailer._send"))

    def post(self, email, **extra):
        return self.client.post("/testflight/requests", json={"email": email, **extra})

    def saved(self):
        with db.db_cursor() as cur:
            cur.execute("SELECT email FROM testflight_requests")
            return [row[0] for row in cur.fetchall()]

    def test_anonymous_request_and_repeat_have_the_same_response(self):
        first = self.post("lifter+ios@example.org")
        self.client.headers["Origin"] = "https://www.quadrille.app"
        again = self.post("LIFTER+ios@example.org")
        for response in (first, again):
            self.assertEqual(response.status_code, 200)
            self.assertEqual(response.json(), {"ok": True})
        self.assertEqual(self.saved(), ["lifter+ios@example.org"])
        self.send.assert_called_once()
        self.assertEqual(self.send.call_args.args[0], "owner@example.org")
        self.assertIn("lifter+ios@example.org", self.send.call_args.args[2])
        self.assertEqual(self.client.get("/testflight/requests").status_code, 405)

    def test_invalid_or_off_site_request_is_not_saved(self):
        self.assertEqual(self.post("missing-domain").status_code, 422)
        self.assertEqual(self.post("a@example.org", name="test").status_code, 422)
        self.client.headers["Origin"] = "https://other.example.org"
        self.assertEqual(self.post("a@example.org").status_code, 403)
        self.assertEqual(self.saved(), [])
        self.send.assert_not_called()

    def test_rate_limit(self):
        for _ in range(5):
            self.assertEqual(self.post("a@example.org").status_code, 200)
        self.assertEqual(self.post("b@example.org").status_code, 429)
        self.assertEqual(self.saved(), ["a@example.org"])
        self.send.assert_called_once()

    def test_mail_failure_does_not_lose_the_request(self):
        self.send.side_effect = OSError("no SMTP")
        with self.assertLogs("testflight", level="WARNING") as log:
            self.assertEqual(self.post("a@example.org").status_code, 200)
        self.assertNotIn("a@example.org", str(log.output))
        self.assertEqual(self.saved(), ["a@example.org"])
