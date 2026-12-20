"""A later Web Push command wins even when an earlier one arrives afterwards."""
import unittest

from push_seq import accept_push_seq, parse_push_seq


class PushSeqTest(unittest.TestCase):
    def test_missing_seq_still_applies(self):
        applied: dict[str, int] = {}
        self.assertTrue(accept_push_seq(applied, "acct-a", None))
        self.assertEqual(applied, {})
        self.assertIsNone(parse_push_seq(None))
        self.assertIsNone(parse_push_seq(""))

    def test_lower_seq_does_not_undo_a_higher_one(self):
        applied: dict[str, int] = {}
        self.assertTrue(accept_push_seq(applied, "acct-a", 2))
        self.assertFalse(accept_push_seq(applied, "acct-a", 1))
        self.assertEqual(applied["acct-a"], 2)

    def test_sequences_are_per_account(self):
        applied: dict[str, int] = {}
        self.assertTrue(accept_push_seq(applied, "acct-a", 5))
        self.assertTrue(accept_push_seq(applied, "acct-b", 1))
        self.assertEqual(applied["acct-b"], 1)

    def test_non_positive_or_non_numeric_seq_is_rejected(self):
        for raw in ("0", "-1", "1.5", "nope", " 1", "1 "):
            with self.subTest(raw=raw):
                with self.assertRaises(ValueError):
                    parse_push_seq(raw)


if __name__ == "__main__":
    unittest.main()
