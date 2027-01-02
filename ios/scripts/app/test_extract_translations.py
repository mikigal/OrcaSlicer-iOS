#!/usr/bin/env python3
"""Tests of extract_translations.py against small catalogs and against the real upstream sources."""
import tempfile
import unittest
from pathlib import Path

import extract_settings
import extract_translations as extract


class Catalog(unittest.TestCase):
    def read(self, text):
        with tempfile.NamedTemporaryFile("w", suffix=".po", encoding="utf-8") as file:
            file.write('#\nmsgid ""\nmsgstr ""\n"Language: pl\\n"\n\n' + text)
            file.flush()
            return extract.read_catalog(Path(file.name))

    def test_texts_of_several_lines_and_escapes(self):
        found = self.read('msgid ""\n"One \\"two\\"\\n"\n"three\\\\n"\nmsgstr ""\n"Jeden „dwa”\\n"\n"trzy\\\\n"\n')
        self.assertEqual(found, {'One "two"\nthree\\n': {None: "Jeden „dwa”\ntrzy\\n"}})

    def test_what_is_not_finished_is_left_out(self):
        found = self.read('#, fuzzy\nmsgid "A"\nmsgstr "a"\n\n#, c-format, fuzzy\nmsgctxt "x"\nmsgid "B"\nmsgstr "b"\n\nmsgid "C"\nmsgstr ""\n\n'
                          '#~ msgid "D"\n#~ msgstr "d"\n\nmsgid "%d E"\nmsgid_plural "%d Es"\nmsgstr[0] "e"\nmsgstr[1] "ee"\n\n'
                          '# AI Translated\n#, c-format\n#| msgid "Old"\nmsgid "F"\nmsgstr "f"\n')
        self.assertEqual(found, {"F": {None: "f"}})

    def test_entries_without_an_empty_line_between_them(self):
        self.assertEqual(self.read('msgid "A"\nmsgstr "a"\nmsgid "B"\nmsgstr "b"\n'), {"A": {None: "a"}, "B": {None: "b"}})

    def test_a_line_in_an_unknown_form_is_an_error(self):
        with self.assertRaises(extract.Damaged):
            self.read('msgid "A\nmsgstr "a"\n')

    def test_the_entry_without_a_context_wins(self):
        found = self.read('msgctxt "Camera View"\nmsgid "Back"\nmsgstr "Widok z tyłu"\n\nmsgid "Back"\nmsgstr "Tył"\n\n'
                          'msgctxt "inches"\nmsgid "g"\nmsgstr "x"\n\nmsgctxt "gram"\nmsgid "g"\nmsgstr "gr"\n')
        self.assertEqual(extract.translation(found["Back"], {"Camera View"}), "Tył")
        self.assertEqual(extract.translation(found["g"], {"gram"}), "gr")
        self.assertIsNone(extract.translation(found["g"], ()))


class RealSources(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.layout = extract_settings.build()[0]
        cls.result = extract.build(cls.layout)

    def test_polish_settings(self):
        table, report = self.result["pl"]
        self.assertEqual(table["Layer height"], "Wysokość warstwy")
        self.assertEqual(table["Generating infill toolpath"], "Generowanie ścieżki narzędzia wypełnienia")
        settings = report["groups"][0]
        self.assertGreater(settings["needed"], 1500)
        self.assertLess(len(settings["missing"]), settings["needed"] * 0.05)

    def test_everything_the_printer_clients_say(self):
        report = self.result["pl"][1]["groups"][-1]
        self.assertEqual(report["name"], "Printers")
        # Add new sentences to supplement/printers.pl.json, or to NOT_SHOWN when no person sees them.
        self.assertEqual(report["missing"], [])
        self.assertGreater(report["needed"], 120)

    def test_only_what_the_app_can_show(self):
        needed = extract.settings_texts(self.layout, {"definitions": [], "plates": [], "printer": [], "filament": [], "process": []})
        self.assertIn("Setting Overrides", needed)
        for table, _ in self.result.values():
            # About 1,300 of them are error codes of printers.
            self.assertLess(len(table), 3500)
            self.assertNotIn("Slice all", table)

    def test_contexts_of_settings(self):
        self.assertEqual(extract.settings_contexts()["g"], {"gram"})

    def test_supplements_hold_only_what_is_needed(self):
        for language, (_, report) in self.result.items():
            self.assertEqual(report["unused"], [], language)


if __name__ == "__main__":
    unittest.main()
