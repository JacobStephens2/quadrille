"""Exercise real middleware, account scoping, persistence and synced workout behavior."""

import io
import json
import os
import runpy
import sys
import unittest
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from fastapi import FastAPI
from fastapi.testclient import TestClient
from test_push_subscription_owner import PostgresTest, auth, db

# Load routers only after the temporary Postgres harness suppresses the real pool.
# isort: split
import api_tokens
import sync_user
import workouts


class DocumentationTest(unittest.TestCase):
    def test_public_guide_and_workout_schema(self):
        app = FastAPI()
        app.include_router(workouts.router)
        with TestClient(app) as client:
            guide = client.get("/workouts/v1/guide")
            self.assertIn("QUADRILLE_API_TOKEN", guide.text)
            self.assertTrue(guide.headers["content-type"].startswith("text/plain"))
            spec = client.get("/workouts/v1/openapi.json").json()
        self.assertEqual(spec["servers"], [{"url": "/api"}])
        paths = spec["paths"]
        self.assertEqual(sum(map(len, paths.values())), 30)
        self.assertIn("nextSet", spec["components"]["schemas"]["Grid"]["properties"])
        self.assertIn(
            "weightUnit", spec["components"]["schemas"]["SetEntry"]["properties"]
        )
        for path, actions in paths.items():
            self.assertTrue(path.startswith("/workouts/v1/"))
            for method, action in actions.items():
                self.assertEqual(action["security"], [{"WorkoutToken": []}])
                if method != "get":
                    headers = {
                        p["name"]
                        for p in action["parameters"]
                        if p["in"] == "header" and p["required"]
                    }
                    self.assertEqual(
                        headers, {"X-Quadrille-Revision", "Idempotency-Key"}
                    )


class AgentTest(PostgresTest):
    def setUp(self):
        with db.db_cursor(commit=True) as cur:
            cur.execute("TRUNCATE users CASCADE")
            cur.execute(
                "INSERT INTO users(email,password_hash,email_verified_at) VALUES "
                "('verified@example.test','unused',now()),('other@example.test','unused',now()) RETURNING id"
            )
            self.uid, self.other = [str(r[0]) for r in cur.fetchall()]
        app = FastAPI()
        for router in [
            auth.router,
            sync_user.router,
            api_tokens.router,
            workouts.router,
        ]:
            app.include_router(router)
        self.client = TestClient(app)
        self.addCleanup(self.client.close)
        self.session = auth._create_session(self.uid, None, None)
        self.headers = {
            "Authorization": "Bearer " + self.session,
            "X-Quadrille-Expected-Account": self.uid,
        }
        self.token = self.create("delete")
        self.revision = 0

    def create(self, access):
        result = self.client.post(
            "/account/api-tokens",
            headers=self.headers,
            json={"name": "Agent", "access": access},
        )
        self.assertEqual(result.status_code, 201, result.text)
        self.assertEqual(result.headers.get("cache-control"), "no-store")
        return result.json()

    def call(
        self,
        path,
        data=None,
        *,
        method=None,
        token=None,
        code=200,
        key=None,
        revision=None,
    ):
        hdr = {"Authorization": "Bearer " + (token or self.token)["secret"]}
        method = method or ("GET" if data is None else "POST")
        if method != "GET":
            hdr.update(
                {
                    "Idempotency-Key": key or str(uuid.uuid4()),
                    "X-Quadrille-Revision": str(
                        self.revision if revision is None else revision
                    ),
                }
            )
        res = self.client.request(
            method, "/workouts/v1/" + path, headers=hdr, json=data
        )
        self.assertEqual(res.status_code, code, res.text)
        if code == 200:
            self.revision = res.json()["revision"]
            return res.json()["result"]

    def test_owner_and_scopes(self):
        reader = self.create("read")
        editor = self.create("edit")
        self.call("today", token=reader)
        self.call("templates", {"name": "Plan"}, token=reader, code=403)
        plan = self.call("templates", {"name": "Plan"}, token=editor)
        self.call("templates/" + plan["id"], method="DELETE", token=editor, code=403)
        for path in ["/auth/me", "/account/api-tokens", "/account/export", "/sync"]:
            hdr = {**self.headers, "Authorization": "Bearer " + self.token["secret"]}
            self.assertEqual(self.client.get(path, headers=hdr).status_code, 401)
        self.assertEqual(self.client.delete("/account", headers=hdr).status_code, 401)
        self.assertEqual(
            self.client.get("/workouts/v1/today", headers=self.headers).status_code, 401
        )
        self.assertEqual(
            self.client.get(
                "/account/api-tokens",
                headers={**self.headers, "X-Quadrille-Expected-Account": self.other},
            ).status_code,
            409,
        )
        tokens = self.client.get("/account/api-tokens", headers=self.headers)
        self.assertNotIn("secret", tokens.text)
        self.assertNotIn(reader["secret"], tokens.text)
        self.assertTrue(any(t["lastUsedAt"] for t in tokens.json()["tokens"]))
        path = "/account/api-tokens/" + self.token["token"]["id"]
        original = self.headers
        self.headers = {
            "Authorization": "Bearer " + auth._create_session(self.other, None, None),
            "X-Quadrille-Expected-Account": self.other,
        }
        self.assertEqual(
            self.client.delete(path, headers=self.headers).status_code, 404
        )
        self.call("templates/" + plan["id"], token=self.create("read"), code=404)
        self.assertEqual(self.client.delete(path, headers=original).status_code, 200)
        self.call("today", code=401)

    def test_workflow(self):
        ex = self.call("exercises", {"name": "Développé"})
        plan = self.call("templates", {"name": "Pull"})
        path = "templates/" + plan["id"]
        for label in ["2A", "2B"]:
            self.call(
                path + "/rows",
                {
                    "displayName": ex["name"],
                    "orderLabel": label,
                    "targetSets": 2,
                    "exerciseId": ex["id"],
                    "repMax": 8,
                    "uses45LbBarbell": True,
                },
            )
        copy = self.call(path + "/duplicate", {"name": "Copy"})
        self.assertEqual(len(self.call("templates/" + copy["id"])["rows"]), 2)
        self.call(path + "/start", {}, code=422)
        key = str(uuid.uuid4())
        before = self.revision
        started = self.call(path + "/start", {"weightUnit": "kg"}, key=key)
        self.assertEqual(
            started,
            self.call(path + "/start", {"weightUnit": "kg"}, key=key, revision=before),
        )
        self.call(
            path + "/start", {"weightUnit": "lb"}, key=key, revision=before, code=409
        )
        self.call(path + "/start", {"weightUnit": "kg"}, revision=before, code=409)
        self.assertEqual(len(self.call("sessions?status=active")), 1)
        sid = "sessions/" + started["id"]
        grid = self.call(sid)
        self.assertEqual(grid["total"], 4)
        next_set = grid["nextSet"]
        for expected in ["2A", "2B", "2A", "2B"]:
            self.assertEqual(next_set["orderLabel"], expected)
            next_set = self.call(
                "sets/" + next_set["setId"],
                {"weight": 100, "reps": 8, "repsInReserve": 2},
                method="PUT",
            )["nextSet"]
        self.assertIsNone(next_set)
        self.call(sid + "/finish", {})
        self.call(sid + "/discard", method="DELETE", code=409)
        self.call(sid + "/notes", {"notes": "great"}, method="PUT")
        current = self.call(path + "/start", {"weightUnit": "lb"})
        snap = self.call("sessions/" + current["id"])
        self.assertTrue(snap["rows"][0]["readyToProgress"])
        self.assertEqual(snap["rows"][0]["previousFirstSetBarbellLoad"]["unit"], "kg")
        self.call(
            "sets/" + snap["nextSet"]["setId"], {"weight": 150, "reps": 8}, method="PUT"
        )
        self.call("sessions/" + current["id"] + "/finish", {})
        history = self.call("exercise-history?name=DÉVELOPPÉ")
        self.assertAlmostEqual(history["heaviestLb"], 220.46226, places=4)
        self.assertEqual(history["sessionCount"], 2)
        self.assertEqual(history["bestSet"]["rpe"], 8)
        report = self.call(
            "equipment", {"exerciseName": "Row", "utcOffsetMinutes": -300}
        )
        self.call(sid, method="DELETE")
        self.assertEqual(self.call("equipment?name=row")["times"][0]["count"], 1)
        self.call("equipment/" + report["id"], method="DELETE")
        self.assertEqual(self.call("equipment?name=row")["reports"], [])
        state = self.client.get("/sync", headers=self.headers).json()
        self.assertEqual(state["revision"], self.revision)
        self.assertEqual(
            sum(bool(s["deletedAt"]) for s in state["payload"]["tables"]["setEntries"]),
            4,
        )
        self.assertEqual(
            self.client.put(
                "/sync",
                headers=self.headers,
                json={"payload": {"tables": {}}, "basedOn": 0},
            ).status_code,
            409,
        )
        self.assertTrue(
            self.client.get(
                "/sync?since=" + str(self.revision), headers=self.headers
            ).json()["unchanged"]
        )
        if os.environ.get("QUADRILLE_TEST_FIXTURE"):
            Path(os.environ["QUADRILLE_TEST_FIXTURE"]).write_text(
                json.dumps(state["payload"])
            )

    def assert_no_saved_replies(self):
        with db.db_cursor() as cur:
            cur.execute("SELECT count(*) FROM workout_requests")
            self.assertEqual(cur.fetchone()[0], 0)

    def test_lifetime(self):
        self.call("templates", {"name": "Saved"})
        self.client.post("/auth/logout", headers=self.headers)
        self.call("today")
        self.headers["Authorization"] = "Bearer " + auth._create_session(
            self.uid, None, None
        )
        self.client.post("/auth/logout-all", headers=self.headers)
        self.call("today", code=401)
        self.assert_no_saved_replies()
        self.headers["Authorization"] = "Bearer " + auth._create_session(
            self.uid, None, None
        )
        self.token = self.create("read")
        with db.db_cursor(commit=True) as cur:
            cur.execute("UPDATE api_tokens SET expires_at=now()")
            cur.execute("UPDATE users SET email_verified_at=NULL")
        self.call("today", code=401)
        self.assertEqual(
            self.client.post(
                "/account/api-tokens", headers=self.headers, json={"name": "A"}
            ).status_code,
            403,
        )

    def test_catalog_plan_and_active_set_edits(self):
        exercise = self.call("exercises", {"name": "Plank", "category": "core"})
        path = "exercises/" + exercise["id"]
        self.assertEqual(self.call("exercises?q=CORE"), [exercise])
        self.assertEqual(self.call(path), exercise)
        self.call(path, {"name": "Plank hold", "loadKind": "timeOnly"}, method="PUT")
        template = self.call("templates", {"name": "A"})
        self.assertEqual(self.call("templates"), [template])
        plan = "templates/" + template["id"]
        self.call(plan, {"name": "Core"}, method="PUT")
        draft = {
            "displayName": "Plank",
            "orderLabel": "1",
            "loadKind": "timeOnly",
            "durationMinSeconds": 30,
            "exerciseId": exercise["id"],
            "targetSets": 1,
        }
        move = self.call(plan + "/rows", draft)
        source = "template-rows/" + move["id"]
        self.call(source, {**draft, "orderLabel": "2"}, method="PUT")
        session = self.call(plan + "/start", {"weightUnit": "lb"})
        self.call(source, method="DELETE")
        self.call(plan, method="DELETE")
        self.call(path, method="DELETE")
        self.assertEqual(self.call("templates"), [])
        self.assertEqual(self.call("exercises"), [])
        active = self.call("today")["active"]
        self.assertEqual(active["session"]["name"], "Core")
        self.assertEqual(active["nextSet"]["orderLabel"], "2")
        first = active["nextSet"]["setId"]
        move_id = active["nextSet"]["sessionExerciseId"]
        extra = self.call("session-exercises/" + move_id + "/sets", {})
        self.assertEqual(extra["setNumber"], 2)
        saved = self.call("sets/" + first, {"seconds": 45}, method="PUT")
        self.assertEqual(saved["set"]["reps"], 45)
        self.assertEqual(saved["nextSet"]["setId"], extra["id"])
        self.call("sets/" + extra["id"], {"status": "skipped"}, method="PUT")
        self.assertEqual(self.call("today")["active"]["skipped"], 1)
        self.call("sets/" + extra["id"], method="DELETE")
        self.call("sessions/" + session["id"] + "/discard", method="DELETE")
        self.assertIsNone(self.call("today")["active"])
        self.assertEqual(self.call("sessions"), [])
        self.call("sessions/log", {"description": "Beach walk\nEasy pace"})
        self.assertIsNone(self.call("sessions")[0]["durationSeconds"])

    def test_password_reset_revokes_delegated_access(self):
        self.call("templates", {"name": "Saved"})
        token = auth.new_opaque_token()
        with db.db_cursor(commit=True) as cur:
            cur.execute(
                "INSERT INTO auth_tokens(user_id,purpose,token_hash,expires_at) "
                "VALUES (%s,'password_reset',%s,now()+interval '1 hour')",
                (self.uid, auth.hash_token(token)),
            )
        response = self.client.post(
            "/auth/password/reset",
            json={"token": token, "password": "example-password"},
        )
        self.assertEqual(response.status_code, 200)
        self.call("today", code=401)
        self.assert_no_saved_replies()

    def test_cookie_and_account_checks(self):
        self.client.cookies.set(auth.COOKIE_NAME, self.session)
        headers = {"X-Quadrille-Expected-Account": self.uid}
        path = "/account/api-tokens"
        self.assertEqual(
            self.client.post(path, json={"name": "Coach"}, headers=headers).status_code,
            403,
        )
        headers["Origin"] = auth.BASE_URL + ".example.test"
        self.assertEqual(
            self.client.post(path, json={"name": "Coach"}, headers=headers).status_code,
            403,
        )
        headers["Origin"] = auth.BASE_URL
        response = self.client.post(path, json={"name": "Coach"}, headers=headers)
        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.json()["token"]["access"], "read")
        self.assertEqual(self.client.get("/workouts/v1/today").status_code, 401)
        with db.db_cursor(commit=True) as cur:
            cur.execute("UPDATE users SET disabled_at=now() WHERE id=%s", (self.uid,))
        self.call("today", code=401)

    def test_replay_still_needs_a_live_token(self):
        key = str(uuid.uuid4())
        inputs = {"name": "Only once"}
        self.call("templates", inputs, key=key)
        self.assertEqual(
            self.client.delete(
                "/account/api-tokens/" + self.token["token"]["id"], headers=self.headers
            ).status_code,
            200,
        )
        self.call("templates", inputs, key=key, revision=0, code=401)
        self.assert_no_saved_replies()

    def test_expiry_and_write_preconditions(self):
        header = {"Authorization": "Bearer " + self.token["secret"]}
        self.assertEqual(
            self.client.post(
                "/workouts/v1/templates", headers=header, json={"name": "A"}
            ).status_code,
            422,
        )
        self.call("templates", {"name": "Bad", "archived": True}, code=422)
        self.assertEqual(self.call("templates"), [])
        with db.db_cursor(commit=True) as cur:
            cur.execute("UPDATE api_tokens SET expires_at=now()")
        self.call("today", code=401)

    def test_first_agent_and_phone_write_share_one_revision(self):
        agent = {
            "Authorization": "Bearer " + self.token["secret"],
            "Idempotency-Key": str(uuid.uuid4()),
            "X-Quadrille-Revision": "0",
        }
        with ThreadPoolExecutor(max_workers=2) as executor:
            phone = executor.submit(
                self.client.put,
                "/sync",
                headers=self.headers,
                json={"payload": {"tables": {}}, "basedOn": 0},
            )
            write = executor.submit(
                self.client.post,
                "/workouts/v1/templates",
                headers=agent,
                json={"name": "Agent plan"},
            )
        self.assertCountEqual(
            [phone.result().status_code, write.result().status_code], [200, 409]
        )
        plans = self.call("templates")
        self.assertEqual(self.revision, 1)
        self.assertEqual(len(plans), int(write.result().status_code == 200))

    def test_installed_skill_reads_and_retries_one_write(self):
        script = (
            Path(__file__).resolve().parents[1]
            / "skills/quadrille/scripts/quadrille.py"
        )
        token = self.token["secret"]

        def run(*args, body="", lose_reply=False):
            stdout, stderr = io.StringIO(), io.StringIO()
            with (
                patch.dict(os.environ, QUADRILLE_API_TOKEN=token),
                patch.object(sys, "argv", [str(script), *args]),
                patch.object(sys, "stdin", io.StringIO(body)),
                redirect_stdout(stdout),
                redirect_stderr(stderr),
                patch("http.client.HTTPSConnection") as https,
            ):

                def send(method, path, *, body, headers):
                    self.assertTrue(path.startswith("/api/workouts/v1/"))
                    result = self.client.request(
                        method, path.removeprefix("/api"), headers=headers, content=body
                    )
                    if lose_reply:
                        raise TimeoutError
                    https.return_value.getresponse.return_value = SimpleNamespace(
                        status=result.status_code, read=lambda: result.content
                    )

                https.return_value.request.side_effect = send
                if lose_reply:
                    with self.assertRaisesRegex(SystemExit, "outcome is unknown"):
                        runpy.run_path(str(script), run_name="__main__")
                else:
                    runpy.run_path(str(script), run_name="__main__")
                https.assert_called_once_with("quadrille.app", timeout=30)
                https.return_value.request.assert_called_once()
            self.assertNotIn(token, stdout.getvalue() + stderr.getvalue())
            if lose_reply:
                return str(uuid.UUID(stderr.getvalue().split()[-1]))
            return json.loads(stdout.getvalue())

        today = run("GET", "/today")
        args = ["POST", "/sessions/log", "--revision", str(today["revision"]), "--json"]
        body = json.dumps({"description": "Easy walk"})
        key = run(*args, body=body, lose_reply=True)
        result = run(*args, "--key", key, body=body)
        history = run("GET", "/sessions", "--query", "status=completed")
        self.assertEqual(result["revision"], 1)
        self.assertEqual([s["id"] for s in history["result"]], [result["result"]["id"]])
        self.assertEqual(history["result"][0]["generalNotes"], "Easy walk")
