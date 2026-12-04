import unittest

from issue_reconciler import text
from issue_reconciler.text import check_plain, sanitize_title

MARKER = text.format_marker("progress", "a" * 16, "b" * 16, "c" * 32)


def pad(prefix: str, n: int) -> str:
    return prefix + "x" * (n - len(prefix))


class LengthTest(unittest.TestCase):
    def test_limits_count_code_points(self) -> None:
        samples = {
            "emoji": "👩‍👩‍👧 done ",
            "combining": "e\u0301 cafe\u0301 ",
            "cjk": "進捗あり ",
            "newline": "line one\nline two ",
            "url": "see https://ghes.example.test/octo-org/sandbox/pull/12 ",
        }
        for name, prefix in samples.items():
            for limit in (150, 350):
                with self.subTest(name=name, limit=limit):
                    exact = pad(prefix, limit)
                    self.assertEqual(text.visible_length(exact), limit)
                    self.assertIsNone(check_plain(exact, limit))
                    self.assertEqual(check_plain(exact + "x", limit), "overlength")


class CheckPlainTest(unittest.TestCase):
    def test_valid_two_lines_with_issue_ref_and_url(self) -> None:
        body = (
            "Implemented parsing for #82.\nPR: https://ghes.example.test/octo-org/sandbox/pull/12"
        )
        self.assertIsNone(check_plain(body, 150))

    def test_reject_rules(self) -> None:
        cases = {
            "": "format_invalid",
            " leading": "format_invalid",
            "trailing\n": "format_invalid",
            "a\nb\nc\nd": "format_invalid",
            "tab\there": "format_invalid",
            "bell\x07": "format_invalid",
            "bidi \u202e trick": "format_invalid",
            "hidden <!-- x": "format_invalid",
            "a <b>bold</b> tag": "format_invalid",
            "## Heading": "format_invalid",
            "```\ncode\n```": "format_invalid",
            "| a | b |": "format_invalid",
            "a | b\n--- | ---": "format_invalid",
            "![img](https://ghes.example.test/x.png)": "format_invalid",
            "very **bold**": "format_invalid",
            "very __bold__": "format_invalid",
            "thanks @alice": "mention",
            "cc @octo-org": "mention",
            "token ghp_" + "A" * 36: "leak_detected",
            "pat github_pat_" + "A" * 30: "leak_detected",
            "key AKIA" + "B" * 16: "leak_detected",
            "-----BEGIN OPENSSH PRIVATE KEY-----": "leak_detected",
            "jwt eyJhbGciOiJI.eyJzdWIiOiIx.c2lnbmF0dXJl": "leak_detected",
            "https://user:pw@ghes.example.test/x": "leak_detected",
            "password = hunter2": "leak_detected",
            "apikey: abc": "leak_detected",
        }
        for body, reason in cases.items():
            with self.subTest(body=body):
                self.assertEqual(check_plain(body, 150), reason)

    def test_email_is_not_a_mention(self) -> None:
        self.assertIsNone(check_plain("mail alice@example.test", 150))

    def test_secret_scan_names_rule(self) -> None:
        self.assertEqual(text.secret_scan("ghs_" + "a" * 30), "github_token")
        self.assertIsNone(text.secret_scan("nothing here"))


class SanitizeTitleTest(unittest.TestCase):
    def test_markdown_and_controls(self) -> None:
        raw = "**Fix** `parser` [bug] #1 <b>|\\ _x_\x00\x1b\n\tnext   line"
        self.assertEqual(sanitize_title(raw), "Fix parser bug 1 b x next line")

    def test_long_title_truncated(self) -> None:
        title = sanitize_title("word " * 40)
        self.assertEqual(len(title), 80)
        self.assertTrue(title.endswith("…"))
        self.assertEqual(sanitize_title("x" * 80), "x" * 80)


class MarkerTest(unittest.TestCase):
    def test_round_trip(self) -> None:
        body = text.with_marker("Progress on #82.", MARKER)
        fields = text.parse_marker(body)
        self.assertEqual(fields, ("progress", "a" * 16, "b" * 16, "c" * 32))
        self.assertEqual(text.visible_body(body), "Progress on #82.")

    def test_marker_in_middle_is_ignored(self) -> None:
        body = "Progress\n\n" + MARKER + "\n\nmore text"
        self.assertIsNone(text.parse_marker(body))
        self.assertEqual(text.visible_body(body), body)

    def test_marker_needs_blank_line_separator(self) -> None:
        self.assertIsNone(text.parse_marker("Progress\n" + MARKER))

    def test_crlf_bodies_parse(self) -> None:
        self.assertIsNotNone(text.parse_marker("Progress\r\n\r\n" + MARKER))

    def test_format_rejects_bad_fields(self) -> None:
        with self.assertRaises(ValueError):
            text.format_marker("progress", "A" * 16, "b" * 16, "c" * 32)


if __name__ == "__main__":
    unittest.main()
