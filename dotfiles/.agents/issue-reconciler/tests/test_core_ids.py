import re
import unittest

from issue_reconciler import schema
from issue_reconciler.ids import IssueRef, RepoIdentity, safe_component


class IdsTest(unittest.TestCase):
    def test_safe_component(self) -> None:
        self.assertEqual(safe_component("octo-org"), "octo-org")
        for bad in (".", "..", "", "a/b", "A", "x" * 101, "a b"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                safe_component(bad)

    def test_identity_lowercases(self) -> None:
        repo = RepoIdentity("GHES.Example.Test", "Octo-Org", "Sandbox")
        self.assertEqual(repo.slug, "octo-org/sandbox")
        self.assertEqual(repo.gh_repo, "ghes.example.test/octo-org/sandbox")
        self.assertEqual(IssueRef(repo, 82).key, "ghes.example.test/octo-org/sandbox#82")
        with self.assertRaises(ValueError):
            IssueRef(repo, 0)


class SchemaTest(unittest.TestCase):
    def test_ref_patterns(self) -> None:
        uuid = "0" * 8 + "-1111-2222-3333-" + "4" * 12
        good = {
            "commit": "a" * 40,
            "merged_pr": "12",
            "ci": "ci:check_run:7",
            "tool_call": f"copilot:{uuid}:toolu_01",
            "decision": "comment:5",
        }
        self.assertEqual(set(good), set(schema.EVIDENCE_KINDS))
        for kind, ref in good.items():
            with self.subTest(kind=kind):
                self.assertTrue(re.match(schema.REF_RE[kind], ref))
                self.assertFalse(re.match(schema.REF_RE[kind], ref + "\n:extra:1"))
        self.assertFalse(re.match(schema.REF_RE["ci"], "ci:check_run:7:8"))
        self.assertFalse(re.match(schema.REF_RE["commit"], "a" * 40 + ":x"))
        self.assertFalse(re.match(schema.REF_RE["merged_pr"], "12:3"))
        self.assertFalse(re.match(schema.REF_RE["decision"], "comment:5:6"))
        self.assertEqual(schema.MARKER_KIND["complete"], "completion")


if __name__ == "__main__":
    unittest.main()
