from pathlib import Path

from issue_reconciler import config
from issue_reconciler.ids import RepoIdentity
from tests.helpers import HOST, IsolatedCase

REPO = RepoIdentity(HOST, "octo-org", "sandbox")
OTHER = RepoIdentity(HOST, "octo-org", "other")


class ConfigTest(IsolatedCase):
    def load(self, toml: str) -> config.Config:
        self.write_config(toml)
        return config.load_config()

    def test_missing_file_disables_hosts(self) -> None:
        cfg = config.load_config()
        self.assertEqual((cfg.hosts, cfg.error), ({}, None))
        self.assertEqual(config.scope_reason(cfg, REPO), "host_disabled")

    def test_valid_config_scopes_repos(self) -> None:
        self.write_config()
        cfg = config.load_config()
        self.assertIsNone(cfg.error)
        host = config.host_scope(cfg, REPO)
        assert host is not None
        self.assertEqual(host.account, "alice")
        self.assertEqual(host.write_modes, frozenset({"interactive"}))
        self.assertEqual(host.closure, "manual")
        self.assertEqual(config.scope_reason(cfg, OTHER), "repo_not_in_scope")

    def test_host_is_case_insensitive_and_repos_optional(self) -> None:
        cfg = self.load(
            'version = 1\n[hosts."GHES.Example.Test"]\nenabled = true\naccount = "alice"\n'
        )
        self.assertIsNotNone(config.host_scope(cfg, OTHER))

    def test_disabled_host(self) -> None:
        cfg = self.load(f'version = 1\n[hosts."{HOST}"]\nenabled = false\naccount = "alice"\n')
        self.assertEqual(config.scope_reason(cfg, REPO), "host_disabled")

    def test_commands_extensions(self) -> None:
        cfg = self.load('version = 1\n[commands]\ntest = ["just test"]\nops = ["omnictl apply"]\n')
        self.assertEqual(cfg.commands, {"test": ("just test",), "ops": ("omnictl apply",)})

    def test_invalid_configs(self) -> None:
        host = f'version = 1\n[hosts."{HOST}"]\naccount = "alice"\n'
        cases = {
            "toml": "version = [",
            "version": "version = 2\n",
            "write_modes": host + 'write_modes = ["plan"]\n',
            "write_modes:shell": host + 'write_modes = ["shell"]\n',
            "unknown_key": host + "colour = 1\n",
            "unknown_key:top": "version = 1\nextra = 1\n",
            "unknown_key:commands": 'version = 1\n[commands]\nbuild = ["make"]\n',
            "closure": host + 'closure = "auto"\n',
            "account": f'version = 1\n[hosts."{HOST}"]\nenabled = true\n',
        }
        for name, toml in cases.items():
            with self.subTest(case=name):
                cfg = self.load(toml)
                self.assertEqual(cfg.error, name.split(":")[0])
                self.assertEqual(config.scope_reason(cfg, REPO), "config_invalid")
                self.assertIsNone(config.host_scope(cfg, REPO))


class SwitchTest(IsolatedCase):
    def test_env_values(self) -> None:
        repo = self.make_repo()
        cases = {
            None: ("on", None),
            "": ("on", None),
            "on": ("on", None),
            "off": ("off", "off"),
            "dry-run": ("dry-run", "dry_run"),
            "yes": ("off", "env_invalid"),
        }
        for value, expected in cases.items():
            env = {} if value is None else {"ISSUE_RECONCILER": value}
            with self.subTest(value=value):
                self.assertEqual(config.switch_reason(repo, env), expected)
                self.assertEqual(config.switch(repo, env), expected[0])

    def test_repo_opt_out(self) -> None:
        repo = self.make_repo()
        self.git(repo, "config", "issue-reconciler.enabled", "false")
        self.assertEqual(config.switch_reason(repo, {}), ("off", "opt_out"))
        self.assertEqual(config.switch_reason(repo, {"ISSUE_RECONCILER": "dry-run"})[1], "opt_out")
        self.git(repo, "config", "issue-reconciler.enabled", "true")
        self.assertEqual(config.switch(repo, {}), "on")

    def test_not_a_repo_is_on(self) -> None:
        self.assertEqual(config.switch(Path(self.tmp), {}), "on")
