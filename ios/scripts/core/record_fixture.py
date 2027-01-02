#!/usr/bin/env python3
"""Records the settings and plates of MockEngine's presets from the core, after build.sh for macosx:

    ios/scripts/core/record_fixture.py

Reads the names in ios/Engine/Fixtures/mock-presets.json and writes mock-calibrations.json and mock-settings.json next to it. Run it
again after an upstream upgrade, a change of the setting definitions or the calibrations, or a new preset in mock-presets.json.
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


def lines(items):  # one item on each line, for readable diffs
    return "[\n" + ",\n".join(json.dumps(item, ensure_ascii=False, separators=(",", ":"), sort_keys=True) for item in items) + "\n]"


def record_calibrations(presets, run):
    """What there is for the first filament of each printer, and what comes of the usual values."""
    recorded = {}
    for printer in presets["printers"]:
        filament = next(preset["name"] for preset in presets["filaments"] if printer["name"] in preset["compatible_printers"])
        recorded[printer["name"]] = items = []
        for calibration in json.loads(run(printer, "--list", "calibrations", "--filament", filament).stdout):
            items.append({"calibration": calibration})
            if calibration["problem"] is None:
                made = run(printer, "--filament", filament, "--calibration", calibration["kind"], "--list", "objects")
                about = "Calibration: "
                items[-1]["info"] = next(json.loads(line[len(about):]) for line in made.stderr.splitlines() if line.startswith(about))
                items[-1]["objects"] = [{key: value[key] for key in ("name", "size", "position")}
                                        for value in json.loads(made.stdout.splitlines()[-1])]  # the engine prints while it arranges
    target = FIXTURES / "mock-calibrations.json"
    target.write_text("{" + ",\n".join(f"{json.dumps(printer)}:{lines(items)}" for printer, items in recorded.items()) + "}\n")
    print(f"{target.relative_to(IOS.parent)}: {sum(map(len, recorded.values()))} calibrations")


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
            return result

        def read(*options):
            return json.loads(run(*options).stdout)

        record_calibrations(presets, run)
        definitions = read(presets["printers"][0], "--list", "definitions")
        own = read(presets["printers"][0], "--list", "object-settings", FIXTURES / "Models/cube-20mm.stl")
        for printer in presets["printers"]:
            plates.append({"printer": printer["name"], "plate": read(printer, "--list", "plate")})
            filaments, processes = ([preset["name"] for preset in presets[kind] if printer["name"] in preset["compatible_printers"]]
                                    for kind in ("filaments", "processes"))
            for filament, process in zip_longest(filaments, processes):
                settings = read(printer, "--list", "settings", "--filament", filament or filaments[0], "--process", process or processes[0])
                for kind, document in settings.items():
                    recorded[kind][document["preset"]] = document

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
