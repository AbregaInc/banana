"""tools/release/status.py says, in words, how what a service serves sits against main."""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("status", ROOT / "tools/release/status.py")
status = importlib.util.module_from_spec(spec); spec.loader.exec_module(status)


def words(live, ancestors=(), have=True, behind=0):
    return status.relation(live, "origin/main", exists=lambda rev: have,
                           is_ancestor=lambda a, b: (a, b) in ancestors, count=lambda a, b: behind)


class RelationTests(unittest.TestCase):
    def test_a_service_that_did_not_answer_is_unknown_not_fine(self):
        self.assertIn("UNKNOWN", words(""))

    def test_a_commit_missing_from_the_clone_says_to_fetch(self):
        self.assertIn("git fetch", words("abc", have=False))

    def test_main_itself(self):
        self.assertEqual(words("abc", {("abc", "origin/main")}, behind=0), "on main, up to date")

    def test_an_older_commit_on_main_is_behind_by_how_many(self):
        self.assertEqual(words("abc", {("abc", "origin/main")}, behind=12), "on main, 12 commit(s) behind")

    def test_a_commit_that_is_not_on_main_is_called_out(self):
        text = words("abc", set(), behind=263)
        self.assertIn("NOT on main", text)
        self.assertIn("263", text)


class NextBuildTests(unittest.TestCase):
    def test_one_past_the_highest_seen_in_tags_or_at_apple(self):
        self.assertEqual(status.next_build_number(["mac-beta-v1.0.8-204", "mac-v1.0.5-187"], [191, 190])[0], 205)
        self.assertEqual(status.next_build_number(["mac-v1.0.5-187"], [191, 190])[0], 192)

    def test_it_says_where_the_highest_came_from(self):
        self.assertEqual(status.next_build_number(["mac-beta-v1.0.8-204"], [191])[1], "a Mac tag")
        self.assertEqual(status.next_build_number(["mac-v1.0.5-187"], [191])[1], "App Store Connect")

    def test_with_nothing_seen_it_starts_at_one(self):
        self.assertEqual(status.next_build_number([], [])[0], 1)

    def test_a_tag_without_a_number_is_ignored(self):
        self.assertEqual(status.next_build_number(["mac-beta-vNEXT"], [10])[0], 11)


if __name__ == "__main__":
    unittest.main()
