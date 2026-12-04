import unittest

from issue_reconciler import commands
from issue_reconciler.commands import classify


class CommandsTest(unittest.TestCase):
    def test_every_builtin_entry(self) -> None:
        for cls, prefixes in commands.BUILTIN.items():
            for prefix in prefixes:
                with self.subTest(prefix=prefix):
                    self.assertEqual(classify(" ".join(prefix) + " --flag", {}), cls)

    def test_wrappers_and_prefixes(self) -> None:
        cases = {
            "cd sub && pytest -q": "test",
            "cd sub; FOO=1 BAR=2 go test ./...": "test",
            "timeout 60 make check": "test",
            "timeout -s KILL 5m cargo test": "test",
            "env -u X CI=1 npm test": "test",
            "sudo -u root systemctl restart nginx": "ops",
            "nice -n 10 time -p bats tests/": "test",
            "mise exec python@3.14 -- python3 -m unittest": "test",
            "mise x -- kubectl apply -f x.yaml": "ops",
            ".venv/bin/pytest": "test",
        }
        for cmd, expected in cases.items():
            with self.subTest(cmd=cmd):
                self.assertEqual(classify(cmd, {}), expected)

    def test_compound_takes_highest_class(self) -> None:
        self.assertEqual(classify("pytest && helm upgrade app ./chart", {}), "ops")
        self.assertEqual(classify("ls | grep x || mise run lint", {}), "test")
        self.assertEqual(classify("echo a\nterraform apply", {}), "ops")

    def test_extensions(self) -> None:
        extra = {"test": ["just test"], "ops": ["omnictl sync"]}
        self.assertEqual(classify("just test unit", extra), "test")
        self.assertEqual(classify("omnictl sync", extra), "ops")
        self.assertIsNone(classify("just build", extra))

    def test_unknown_and_read_only(self) -> None:
        for cmd in ("ls -la", "kubectl get pods", "helm list", "git commit -m x", "cd x", ""):
            with self.subTest(cmd=cmd):
                self.assertIsNone(classify(cmd, {}))


if __name__ == "__main__":
    unittest.main()
