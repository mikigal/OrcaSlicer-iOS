#!/usr/bin/env python3
"""Records the settings and plates of MockEngine's presets from the core, after build.sh for macosx:

    ios/scripts/core/record_fixture.py

Reads the names in ios/Engine/Fixtures/mock-presets.json and writes mock-settings.json next to it. Run it again after an
upstream upgrade, a change of the setting definitions, or a new preset in mock-presets.json.
"""
import json
import subprocess
import sys
import tempfile
from itertools import zip_longest
from pathlib import Path

IOS = Path(__file__).resolve().parents[2]
FIXTURES = IOS / "Engine/Fixtures"
CLI = IOS / "build/macosx/core/Core/slicer-cli"


def main():
    presets = json.loads((FIXTURES / "mock-presets.json").read_text())
    recorded = {"printer": {}, "filament": {}, "process": {}}
    plates = []
    with tempfile.TemporaryDirectory() as data:

        def run(printer, *options):
            command = [CLI, "--resources", IOS.parent / "resources", "--data", data, "--vendor", printer["vendor"],
                       "--printer", printer["name"], *options]
            result = subprocess.run(command, capture_output=True, text=True)
            if result.returncode != 0:
                sys.exit(f"error: {printer['name']}: {result.stderr}")
            return json.loads(result.stdout)

        definitions = run(presets["printers"][0], "--list", "definitions")
        own = run(presets["printers"][0], "--list", "object-settings", FIXTURES / "Models/cube-20mm.stl")
        for printer in presets["printers"]:
            plates.append({"printer": printer["name"], "plate": run(printer, "--list", "plate")})
            filaments, processes = ([preset["name"] for preset in presets[kind] if printer["name"] in preset["compatible_printers"]]
                                    for kind in ("filaments", "processes"))
            for filament, process in zip_longest(filaments, processes):
                settings = run(printer, "--list", "settings", "--filament", filament or filaments[0], "--process", process or processes[0])
                for kind, document in settings.items():
                    recorded[kind][document["preset"]] = document

    def lines(items):  # one item on each line, for readable diffs
        return "[\n" + ",\n".join(json.dumps(item, ensure_ascii=False, separators=(",", ":"), sort_keys=True) for item in items) + "\n]"

    for kind, names in (("printer", "printers"), ("filament", "filaments"), ("process", "processes")):
        missing = {preset["name"] for preset in presets[names]} - set(recorded[kind])
        if missing:
            sys.exit(f"error: not recorded: {sorted(missing)}")
    keys = {target: sorted(settings["values"]) for target, settings in own.items()}
    parts = {"definitions": definitions, "plates": plates, **{kind: documents.values() for kind, documents in recorded.items()}}
    target = FIXTURES / "mock-settings.json"
    target.write_text("{" + ",\n".join([f'"objectKeys":{json.dumps(keys)}', *(f'"{name}":{lines(items)}' for name, items in parts.items())]) + "}\n")
    print(f"{target.relative_to(IOS.parent)}: {len(definitions)} settings, "
          + ", ".join(f"{len(documents)} {kind}" for kind, documents in recorded.items()))


if __name__ == "__main__":
    main()
