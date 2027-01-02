#!/usr/bin/env python3
"""Collects the English texts for the error codes of Bambu Lab's printers and the names of filaments in one small file for
BambuErrorTexts, and the names of their models in another one for BambuModelNames.

    ios/scripts/core/printer_errors.py                 writes ios/build/Generated/Printers/bambu-errors.json
    ios/scripts/core/printer_errors.py /tmp/out.json   and always bambu-models.json beside it

Upstream ships the texts in resources/hms, one file for each model that is named by the beginning of its serial number, with all
languages and notices. Most texts are the same everywhere, so the differences are kept apart. The models and filaments are in
resources/printers.
Run it again after an upgrade.
"""
import collections
import json
import pathlib
import sys

ios = pathlib.Path(__file__).resolve().parents[2]


def model_names():
    """Code -> name, "C12" -> "Bambu Lab P1S". The X1 announces itself with the longer one of its two codes (community notes)."""
    names = {}
    for path in sorted((ios.parent / "resources/printers").glob("*.json")):
        newest = json.loads(path.read_text(encoding="utf-8")).get("00.00.00.00")
        if newest and newest.get("display_name"):
            names.update({newest[key]: newest["display_name"] for key in ("model_id", "printer_type") if newest.get(key)})
    return names


def filament_names():
    """Number -> name, "GFA00" -> "Bambu PLA Basic". "Generic PLA" says no more than the material, so it is left out."""
    filaments = json.loads((ios.parent / "resources/printers/bambu_filament_ids.json").read_text(encoding="utf-8"))["filaments"].values()
    return {filament["bambu_id"]: filament["name"] for filament in filaments if filament["vendor"] != "Generic"}


def main():
    output = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ios / "build/Generated/Printers/bambu-errors.json"
    models = {}
    for path in sorted((ios.parent / "resources/hms").glob("hms_en_*.json")):
        entries = json.loads(path.read_text(encoding="utf-8"))["data"]["device_error"]["en"]
        models[path.stem.split("_")[-1]] = {entry["ecode"].upper(): " ".join(entry["intro"].split()) for entry in entries if entry["intro"].strip()}
    if not models:
        sys.exit("resources/hms has no English files any more")

    counts = collections.defaultdict(collections.Counter)
    for texts in models.values():
        for code, text in texts.items():
            counts[code][text] += 1
    # The same order every time, also when two texts are equally frequent.
    common = {code: min(texts, key=lambda text: (-texts[text], text)) for code, texts in sorted(counts.items())}
    differences = {model: {code: text for code, text in sorted(texts.items()) if common[code] != text} for model, texts in models.items()}

    filaments = filament_names()
    if not filaments:
        sys.exit("resources/printers/bambu_filament_ids.json has no names any more")

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps({"texts": common, "models": differences, "filaments": filaments}, ensure_ascii=False, separators=(",", ":"), sort_keys=True), encoding="utf-8")
    print(f"{output}: {len(common)} texts, {sum(map(len, differences.values()))} that differ on a model, {len(filaments)} filaments, {output.stat().st_size // 1024} KB")

    names = model_names()
    if not names:
        sys.exit("resources/printers has no models any more")
    path = output.with_name("bambu-models.json")
    path.write_text(json.dumps(names, ensure_ascii=False, separators=(",", ":"), sort_keys=True), encoding="utf-8")
    print(f"{path}: {len(names)} codes of models")


if __name__ == "__main__":
    main()
