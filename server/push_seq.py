"""Order Web Push schedule and cancel commands for one account.

The browser attaches the session cookie when a request is sent, not when the
client decides to send it. Cancel is therefore posted immediately, and each
command carries a sequence. A sequence below the last one applied for that
user does not apply, so a slow schedule cannot undo a cancel that already
won. A missing sequence is a legacy client and still applies.
"""


def parse_push_seq(raw: str | None) -> int | None:
    if raw is None or raw == "":
        return None
    if not raw.isdigit():
        raise ValueError("invalid push sequence")
    seq = int(raw)
    if seq <= 0:
        raise ValueError("invalid push sequence")
    return seq


def accept_push_seq(applied: dict[str, int], user_id: str, seq: int | None) -> bool:
    if seq is None:
        return True
    previous = applied.get(user_id)
    if previous is not None and seq < previous:
        return False
    applied[user_id] = seq
    return True
