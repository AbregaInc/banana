import csv
import io
import pathlib
import subprocess
import sys
import unittest


class PanelScreenshots(unittest.TestCase):
    folder = None

    def setUp(self):
        if self.folder is None:
            self.skipTest("Pass the directory containing the simulator screenshots")

    def words(self, device, scene):
        path = self.folder / f"{device} {scene}.png"
        result = subprocess.run(
            ["tesseract", str(path), "stdout", "--psm", "11", "tsv"],
            capture_output=True, check=True, text=True,
        )
        return list(csv.DictReader(io.StringIO(result.stdout), delimiter="\t"))

    def first(self, words, label):
        for word in words:
            if word["text"].strip(" ()|").lower() == label.lower():
                return word
        self.fail(f"Missing visible label {label!r}")

    def test_inbox_lane_names_are_fully_visible(self):
        for device in ["iPhone", "iPad"]:
            with self.subTest(device=device):
                words = self.words(device, "Inbox")
                for title in ["Inbox", "Main", "Secondary"]:
                    self.first(words, title)

    def test_inbox_lanes_share_the_panel_toolbar(self):
        for device in ["iPhone", "iPad"]:
            reference = self.first(self.words(device, "Reference"), "Notes")
            center = int(reference["top"]) + int(reference["height"]) / 2
            for scene in ["Inbox", "Secondary"]:
                with self.subTest(device=device, scene=scene):
                    words = self.words(device, scene)
                    main = self.first(words, "Main")
                    secondary = self.first(words, "Secondary")
                    self.assertLess(int(main["left"]) + int(main["width"]), int(secondary["left"]))
                    for segment in [main, secondary]:
                        midpoint = int(segment["top"]) + int(segment["height"]) / 2
                        self.assertLess(abs(midpoint - center), int(reference["height"]) / 2)

    def test_large_type_inbox_has_space_for_the_group_name(self):
        if not (self.folder / "iPad Large Inbox.png").exists():
            self.skipTest("Capture accessibility sizes to check the enlarged layout")
        for device in ["iPhone", "iPad"]:
            with self.subTest(device=device):
                words = self.words(device, "Large Inbox")
                text = " ".join(word["text"] for word in words if word["text"]).lower()
                self.assertIn("study group", text)
                self.assertNotIn("select a conversation", text)

    def test_offline_composer_visible_below_last_message(self):
        for device in ["iPhone", "iPad"]:
            with self.subTest(device=device):
                words = self.words(device, "Conversation")
                composer = self.first(words, "offline")
                last_message = next(word for word in words if "example.org/reading" in word["text"].lower())
                self.assertGreater(int(composer["top"]), int(last_message["top"]) + int(last_message["height"]))


if __name__ == "__main__":
    PanelScreenshots.folder = pathlib.Path(sys.argv.pop(1))
    unittest.main()
