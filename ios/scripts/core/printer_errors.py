#!/usr/bin/env python3
"""Collects the English texts for the error codes of Bambu Lab's printers in one small file for BambuErrorTexts.

    ios/scripts/core/printer_errors.py                 writes ios/build/Generated/Printers/bambu-errors.json
    ios/scripts/core/printer_errors.py /tmp/out.json

Upstream ships them in resources/hms, one file for each model that is named by the beginning of its serial number, with all
languages and notices. Most texts are the same everywhere, so the differences are kept apart. Run it again after an upgrade.
"""
import collections
import json
import pathlib
import sys

ios = pathlib.Path(__file__).resolve().parents[2]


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

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps({"texts": common, "models": differences}, ensure_ascii=False, separators=(",", ":"), sort_keys=True), encoding="utf-8")
    print(f"{output}: {len(common)} texts, {sum(map(len, differences.values()))} that differ on a model, {output.stat().st_size // 1024} KB")


if __name__ == "__main__":
    main()
