#!/usr/bin/env python3
"""Make one authenticated Quadrille workout request. No redirects or implicit retries."""

import argparse
import http.client
import json
import os
import re
import sys
from urllib.parse import urlencode
from uuid import UUID, uuid4


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("method", choices=("GET", "POST", "PUT", "DELETE"))
    parser.add_argument("path", help="Workout path such as /today or /sessions/ID")
    parser.add_argument("--query", help="One GET parameter, e.g. 'name=Bench Press'")
    parser.add_argument("--revision", type=int, help="Last read account revision")
    parser.add_argument("--key", type=UUID, help="Reuse the original UUID on a retry")
    parser.add_argument(
        "--json", action="store_true", help="Read a JSON object from stdin"
    )
    args = parser.parse_args()

    if not re.fullmatch(r"/[a-z][a-z-]*(?:/[A-Za-z0-9_-]+)*", args.path):
        parser.error(
            "Use a relative workout path and supply query parameters separately"
        )
    target = "/api/workouts/v1" + args.path
    if args.query is not None:
        field, separator, value = args.query.partition("=")
        if (
            args.method != "GET"
            or field not in {"name", "q", "status"}
            or not separator
        ):
            parser.error("Use --query with GET and name=, q= or status=")
        target += "?" + urlencode({field: value})

    headers = {"Accept": "application/json"}
    body = None
    if args.json:
        if args.method not in ("POST", "PUT"):
            parser.error("Only POST and PUT accept JSON")
        try:
            data = json.load(sys.stdin)
            if not isinstance(data, dict):
                raise TypeError
            body = json.dumps(data, allow_nan=False).encode()
        except (ValueError, TypeError):
            parser.error("Supply a single JSON object on stdin")
        headers["Content-Type"] = "application/json"

    if args.method == "GET":
        if args.revision is not None or args.key is not None:
            parser.error("Only writes use a revision and request key")
    elif args.revision is None or args.revision < 0:
        parser.error("Read the account first and supply --revision")

    token = os.environ.get("QUADRILLE_API_TOKEN", "")
    if not re.fullmatch(r"quad_[A-Za-z0-9_-]+", token):
        sys.exit("Configure QUADRILLE_API_TOKEN in the agent's secret store.")
    headers["Authorization"] = "Bearer " + token
    if args.method != "GET":
        headers["X-Quadrille-Revision"] = str(args.revision)
        key = str(args.key or uuid4())
        headers["Idempotency-Key"] = key
        print(f"Idempotency-Key: {key}", file=sys.stderr, flush=True)

    conn = http.client.HTTPSConnection("quadrille.app", timeout=30)
    try:
        conn.request(args.method, target, body=body, headers=headers)
        response = conn.getresponse()
        status = response.status
        if 300 <= status < 400:
            sys.exit(f"HTTP {status}. Refusing redirect.")
        raw = response.read()
    except (OSError, http.client.HTTPException):
        sys.exit("Connection failed. The outcome is unknown. Preserve the request key.")
    finally:
        conn.close()
    try:
        result = json.loads(raw)
    except (ValueError, UnicodeError):
        sys.exit(f"HTTP {status}. Unexpected reply. Preserve the request key.")
    if not 200 <= status < 300:
        detail = result.get("detail") if isinstance(result, dict) else None
        message = detail if isinstance(detail, str) else "Check the API guide."
        sys.exit(f"HTTP {status}. {message}")
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
