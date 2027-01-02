#!/usr/bin/env python3
"""Compares a sliced 3MF of the desktop app's command line with one of our core:

    compare_sliced.py CASE DESKTOP.3mf CORE.3mf

Left out is what differs by design. The command line also saves the models and draws pictures. It does not write the numbers of
the printer model and of the filaments, the time of the first layer in the JSON, and the extruders of the filaments among the
plate's settings. The desktop's window writes all of them, and we follow that. It also writes some settings only when they
have a value. Colours and the numbers of objects are never the same.
"""
import hashlib
import json
import re
import sys
import zipfile

case, *files = sys.argv[1:4]


def without(pattern, text):
    return [line for line in re.sub(pattern, "", text).splitlines() if line.strip()]


def read(path):
    with zipfile.ZipFile(path) as archive:
        names = [name for name in archive.namelist() if not name.startswith("3D/") and not name.endswith(".png")]
        text = {name: archive.read(name).decode() for name in names}
    found = {"entries": sorted(names)}
    gcode = text["Metadata/plate_1.gcode"].encode()
    found["checksum"] = text["Metadata/plate_1.gcode.md5"] == hashlib.md5(gcode).hexdigest().upper()
    found["slice_info"] = without(r'<metadata key="printer_model_id".*|(identify_id|tray_info_idx|color)="[^"]*"',
                                  text["Metadata/slice_info.config"])
    found["plate settings"] = without(r'(?s)<object .*?</object>|<model_instance>.*?</model_instance>|<assemble>.*?</assemble>|'
                                      r'<metadata key="((thumbnail|thumbnail_no_light|top|pick)_file|filament_maps|filament_volume_maps)"[^>]*>',
                                      text["Metadata/model_settings.config"])
    plate = json.loads(text["Metadata/plate_1.json"])
    for item in plate["bbox_objects"]:
        del item["id"]
    found["plate"] = {key: value for key, value in plate.items() if key not in ("first_layer_time", "filament_colors")}
    found["filament sequence"] = json.loads(text["Metadata/filament_sequence.json"])
    settings = json.loads(text["Metadata/project_settings.config"])
    found.update({"setting " + key: value for key, value in settings.items()
                  if any(value) and key not in ("filament_colour", "filament_multi_colour", "filament_colour_type", "filament_ids")})
    return found


desktop, core = map(read, files)
different = [key for key in {**desktop, **core} if desktop.get(key) != core.get(key)]
for key in different:
    print(f"{case}: {key}: desktop {desktop.get(key)}, core {core.get(key)}", file=sys.stderr)
if different or not core["checksum"]:
    sys.exit(f"{case}: DIFFERENT sliced 3MF")
print(f"{case}: same sliced 3MF, {len(core)} values")
