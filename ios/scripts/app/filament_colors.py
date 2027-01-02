#!/usr/bin/env python3
"""Collects Bambu Lab's names for the colours of its filaments, as they are printed on the spools, in one small file for the app.

    ios/scripts/app/filament_colors.py                 writes ios/build/Generated/Settings/filament-colors.json
    ios/scripts/app/filament_colors.py /tmp/out.json

Upstream ships them in resources/profiles/BBL/filament. Only filaments of a single colour: a printer tells no others.
"""
import json
import pathlib
import sys

ios = pathlib.Path(__file__).resolve().parents[2]


def main():
    output = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ios / "build/Generated/Settings/filament-colors.json"
    entries = json.loads((ios.parent / "resources/profiles/BBL/filament/filaments_color_codes.json").read_text(encoding="utf-8"))["data"]
    colors = {}
    for entry in entries:
        if len(entry["fila_color"]) == 1:
            found = {"id": entry["fila_id"], "product": entry["fila_type"], "name": entry["fila_color_name"]["en"]}
            colors.setdefault(entry["fila_color"][0].lstrip("#")[:6].upper(), []).append(found)
    if len(colors) < 50:
        sys.exit("filaments_color_codes.json has hardly any colours any more")
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(colors, ensure_ascii=False, separators=(",", ":"), sort_keys=True), encoding="utf-8")


if __name__ == "__main__":
    main()
