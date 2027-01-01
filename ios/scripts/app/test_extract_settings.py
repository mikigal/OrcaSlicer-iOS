#!/usr/bin/env python3
"""Tests of extract_settings.py against the real upstream sources and against changed copies of them."""
import tempfile
import unittest
from pathlib import Path

import extract_settings as extract


def keys(layout, title=None):
    return [o["key"] for s in layout for p in s["pages"] if title in (None, p["title"])
            for g in p["groups"] for l in g["lines"] for o in l["options"]]


class RealSources(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.layout, cls.definitions, cls.report, cls.problems = extract.build()

    def test_every_stored_setting_is_shown_or_excluded(self):
        self.assertEqual(self.problems, [])
        shown = set(keys(self.layout))
        for kind, stored in extract.preset_keys().items():
            self.assertEqual([k for k in stored if k not in shown and k not in extract.EXCLUDED], [], kind)

    def test_excluded_settings_still_exist_upstream(self):
        stored = {k for v in extract.preset_keys().values() for k in v}
        ids = {"print_settings_id", "filament_settings_id", "printer_settings_id", "filament_self_index"}
        self.assertEqual(sorted(set(extract.EXCLUDED) - stored - ids), [])

    def test_lines_with_loops_helpers_and_several_options(self):
        motion = keys(self.layout, "Motion ability")
        self.assertIn("machine_max_jerk_e", motion)
        self.assertIn("filament_ironing_speed", keys(self.layout, "Setting Overrides"))
        self.assertIn("retraction_length", keys(self.layout, "Extruder"))
        lines = [l for s in self.layout for p in s["pages"] for g in p["groups"] for l in g["lines"]]
        chamber = next(l for l in lines if l.get("label") == "Chamber temperature")
        self.assertEqual([o["label"] for o in chamber["options"]], ["Target", "Minimal"])

    def test_definitions(self):
        d = self.definitions
        self.assertEqual((d["layer_height"]["label"], d["layer_height"]["unit"], d["layer_height"]["default"]), ("Layer height", "mm", "0.2"))
        self.assertEqual(d["seam_position"]["default"], "aligned")
        self.assertEqual(d["machine_max_speed_x"]["fullLabel"], "Maximum speed X")
        self.assertTrue(d["filament_z_hop"]["nullable"])


class ChangedSources(unittest.TestCase):
    """What an upgrade may bring."""

    def change(self, name, old, new):
        path = getattr(extract, name)
        text = path.read_text(encoding="utf-8")
        self.assertIn(old, text)
        folder = tempfile.TemporaryDirectory()
        copy = Path(folder.name) / path.name
        copy.write_text(text.replace(old, new, 1), encoding="utf-8")
        setattr(extract, name, copy)
        self.addCleanup(setattr, extract, name, path)
        self.addCleanup(folder.cleanup)

    def test_a_setting_without_a_line_goes_to_other(self):
        self.change("TAB", 'optgroup->append_single_option_line("seam_gap"', '// ("seam_gap"')
        self.assertIn("seam_gap", keys(extract.build()[0], "Other"))

    def test_a_line_in_an_unknown_form_is_an_error(self):
        self.change("TAB", 'optgroup->append_single_option_line("seam_gap"', 'optgroup->append_single_option_line(make_key("seam_gap")')
        with self.assertRaises(extract.Unsupported):
            extract.build()

    def test_a_new_page_is_an_error_until_it_has_a_place(self):
        self.change("TAB", 'add_options_page(L("Cooling")', 'add_options_page(L("Warming")')
        with self.assertRaises(extract.Unsupported):
            extract.build()


if __name__ == "__main__":
    unittest.main()
