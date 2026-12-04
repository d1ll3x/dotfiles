import hashlib
import unittest

from issue_reconciler import canon

ISSUE = "ghes.example.test/octo-org/sandbox#82"
CRITERIA = [{"i": 1, "t": "Parser handles ünïcode"}, {"i": 2, "t": "Docs"}]
CI = {
    "kind": "ci",
    "source": "check_run",
    "name": "lint",
    "app": "actions",
    "sha": "a" * 40,
    "conclusion": "success",
}
COMMITS = [{"kind": "commit", "sha": "b" * 40}, {"kind": "commit", "sha": "a" * 40}]


class CanonTest(unittest.TestCase):
    def test_encoding_is_key_order_independent_and_utf8(self) -> None:
        self.assertEqual(canon.canon({"b": 1, "a": "ü"}), canon.canon({"a": "ü", "b": 1}))
        self.assertEqual(canon.canon({"a": "ü"}), '{"a":"ü"}'.encode())
        with self.assertRaises(ValueError):
            canon.canon(float("nan"))

    def test_blocker_digest_matches_spelled_out_bytes(self) -> None:
        raw = (
            '{"data":{"blocker":"waiting-on-dns","issue":"' + ISSUE + '","state":"open"},'
            '"kind":"blocker","v":1}'
        )
        expected = hashlib.sha256(raw.encode()).hexdigest()
        self.assertEqual(canon.blocker_digest(ISSUE, "waiting-on-dns", "open"), expected)

    def test_unordered_inputs_are_sorted(self) -> None:
        criteria = canon.digest("criteria", CRITERIA)
        a = canon.completion_digest(ISSUE, criteria, [(1, "met", COMMITS)], [CI])
        b = canon.completion_digest(ISSUE, criteria, [(1, "met", COMMITS[::-1])], [CI])
        self.assertEqual(a, b)
        p1 = canon.progress_digest(
            ISSUE, None, status=[], level="pushed", pr=None, ops=["b", "a", "a"]
        )
        p2 = canon.progress_digest(ISSUE, None, status=[], level="pushed", pr=None, ops=["a", "b"])
        self.assertEqual(p1, p2)

    def test_unicode_is_not_normalized(self) -> None:
        composed = canon.digest("criteria", [{"i": 1, "t": "caf\u00e9"}])
        decomposed = canon.digest("criteria", [{"i": 1, "t": "cafe\u0301"}])
        self.assertNotEqual(composed, decomposed)

    def test_golden_vectors(self) -> None:
        criteria = canon.digest("criteria", CRITERIA)
        revision = canon.digest(
            "issue-revision",
            {
                "title": "T",
                "body_sha256": canon.sha256_text("b"),
                "state": "OPEN",
                "type": "Task",
                "assignees": ["alice"],
            },
        )
        vectors = {
            "criteria": (
                criteria,
                "9016ff0c0b9cb3accf69cafb06f0fcbbcad13a4d9ded19764b98790fb6b4b416",
            ),
            "issue-revision": (
                revision,
                "fdfdc7813543351ec14bd8231407c39184e313ab878fc476fd011887b61df2ba",
            ),
            "progress": (
                canon.progress_digest(
                    ISSUE,
                    criteria,
                    status=[(1, "met"), (2, "unmet")],
                    level="pushed",
                    pr=(12, "OPEN"),
                    ops=["deploy", "apply"],
                ),
                "63673276c2bd404a437e97c91fba97027e6db5c32f60538292bf4db1722497fd",
            ),
            "blocker": (
                canon.blocker_digest(ISSUE, "waiting-on-dns", "open"),
                "b582f6e36039034caff5f87564ae15c65839de1a6bb2f1373fdebe2961b56ad5",
            ),
            "completion-evidence": (
                canon.completion_digest(
                    ISSUE, criteria, [(1, "met", COMMITS), (2, "met", [])], [CI]
                ),
                "7e822797ae6c824ab8bda67800be495dc0bc507a8b90e8d6311924d30f9b611b",
            ),
            "milestone-progress": (canon.milestone_id(ISSUE, "progress"), "d8e42a3b7862fbf6"),
            "milestone-blocker": (
                canon.milestone_id(ISSUE, "blocker", blocker="waiting-on-dns"),
                "150826fbd8c0ff64",
            ),
            "milestone-completion": (
                canon.milestone_id(ISSUE, "completion", criteria=criteria),
                "fc9662dd621a68a5",
            ),
        }
        for name, (got, want) in vectors.items():
            with self.subTest(name=name):
                self.assertEqual(got, want)


if __name__ == "__main__":
    unittest.main()
