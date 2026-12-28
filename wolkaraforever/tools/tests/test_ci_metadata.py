import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from check_ci_metadata import check_published, pr_problems, release_problems, version_parts


class MetadataTests(unittest.TestCase):
    def test_pr_requires_current_source_and_complete_summary(self):
        body = """## Verification
Source SHA: abc
Devices/modes: iPhone Duo, iPad Pro M5
Checks/results: both passed
Risks: physical device untested
## Documentation
Updated
"""
        self.assertEqual(pr_problems(body, "abc"), [])
        self.assertIn("Source SHA must match the current PR head", pr_problems(body, "def"))
        self.assertTrue(pr_problems("## Verification\nSource SHA: abc\n", "abc"))
        self.assertTrue(pr_problems("No summary", "abc"))

    def test_release_requires_descriptive_title_links_and_credit(self):
        notes = """## Fixes
Improved imports.
## PR's
- [#190](https://github.com/jklock/wolkaraforever/pull/190)
## Contributors
@jklock
"""
        subjects = ["fix: import archives (#190)", "docs: update guide"]
        self.assertEqual(release_problems("v1.3.2", "v1.3.2 - Imports", notes, subjects), [])
        self.assertTrue(release_problems("v1.3.2", "v1.3.2", notes, subjects))
        self.assertIn("missing PR link for #191",
                      release_problems("v1.3.2", "v1.3.2 - Imports", notes,
                                       subjects + ["fix: another change (#191)"]))

    def test_published_release_checks_source_and_assets(self):
        self.assertEqual(version_parts("v1.3"), (1, 3, 0))
        self.assertIsNone(version_parts("not-a-tag"))
        notes = """## Fixes
Imports.
## PR's
- [#190](https://github.com/jklock/wolkaraforever/pull/190)
## Contributors
@jklock
"""
        event = {"release": {"tag_name": "v1.3.2", "name": "v1.3.2 - Imports",
                             "body": notes, "assets": []}}
        def git_result(*args):
            if args[0] == "rev-parse":
                return "target"
            if args[0] == "tag":
                return "v1.3\nv1.3.1\nv1.3.2"
            if args[0] == "diff":
                return "CHANGELOG.md"
            if args[0] == "log":
                return "fix: imports (#190)"
            self.fail(args)
        with patch("check_ci_metadata.git", side_effect=git_result), \
                patch("check_ci_metadata.subprocess.run"):
            self.assertEqual(check_published(event), [])
            event["release"]["assets"] = [{"name": "app.ipa"}]
            self.assertIn("source releases must not contain uploaded assets", check_published(event))


if __name__ == "__main__":
    unittest.main()
