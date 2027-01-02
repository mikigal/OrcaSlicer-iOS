#!/usr/bin/env python3
"""Compares a sliced 3MF of the desktop app's command line with one of our core:

    compare_sliced.py CASE DESKTOP.3mf CORE.3mf [PLATE]

PLATE is the number of the plate in DESKTOP.3mf when it is from a project with several. Ours always has the number 1.

Left out is what differs by design. The command line also saves the models and draws pictures. It does not write the numbers of
the printer model and of the filaments, the time of the first layer in the JSON, and the extruders of the filaments among the
plate's settings. The desktop's window writes all of them, and we follow that. It also writes some settings only when they
have a value, and how many values each filament has only when it is not always one. Colours and the numbers of objects are
never the same. The engine writes the filaments of layers in any order, and spaces in the sizes of pictures come from the file
of the preset.
"""
import hashlib
import json
import re
import sys
import zipfile

case, *files = sys.argv[1:4]
plate_number = int(sys.argv[4]) if len(sys.argv) > 4 else None


def without(pattern, text):
    return [line for line in re.sub(pattern, "", text).splitlines() if line.strip()]


def leave_one_plate(text, number):
    """What the file would have if this was the only plate of its project."""
    text = {name.replace(f"Metadata/plate_{number}.", "Metadata/plate_1."): content for name, content in text.items()}
    text["Metadata/model_settings.config"] = re.sub(
        r"(?s) *<plate>.*?</plate>\n", lambda plate: plate[0] if f'key="plater_id" value="{number}"' in plate[0] else "",
        text["Metadata/model_settings.config"]).replace(f'key="plater_id" value="{number}"', 'key="plater_id" value="1"').replace(
            f"Metadata/plate_{number}.", "Metadata/plate_1.")
    text["Metadata/slice_info.config"] = text["Metadata/slice_info.config"].replace(f'key="index" value="{number}"', 'key="index" value="1"')
    text["Metadata/filament_sequence.json"] = json.dumps({"plate_1": json.loads(text["Metadata/filament_sequence.json"])[f"plate_{number}"]})
    settings = json.loads(text["Metadata/project_settings.config"])
    for key in ("wipe_tower_x", "wipe_tower_y"):
        settings[key] = [settings[key][number - 1]]
    text["Metadata/project_settings.config"] = json.dumps(settings)
    return text


def read(path, number=None):
    with zipfile.ZipFile(path) as archive:
        names = [name for name in archive.namelist() if not name.startswith("3D/") and not name.endswith(".png")]
        text = {name: archive.read(name).decode() for name in names}
    if number is not None:
        text = leave_one_plate(text, number)
        names = list(text)
    found = {"entries": sorted(names)}
    gcode = text["Metadata/plate_1.gcode"].encode()
    found["checksum"] = text["Metadata/plate_1.gcode.md5"] == hashlib.md5(gcode).hexdigest().upper()
    found["slice_info"] = without(r'<metadata key="printer_model_id".*|(identify_id|tray_info_idx|color)="[^"]*"',
                                  re.sub(r'(?<=key="first_layer_time" value=")[\d.]+', lambda time: f"{float(time[0]):.1f}",
                                         text["Metadata/slice_info.config"]))
    layers = [line for line in found["slice_info"] if "<layer_filament_list " in line]
    found["slice_info"] = [line for line in found["slice_info"] if line not in layers] + sorted(layers)
    found["plate settings"] = without(r'(?s)<object .*?</object>|<model_instance>.*?</model_instance>|<assemble>.*?</assemble>|'
                                      r'<metadata key="((thumbnail|thumbnail_no_light|top|pick)_file|filament_maps|filament_volume_maps)"[^>]*>',
                                      text["Metadata/model_settings.config"])
    plate = json.loads(text["Metadata/plate_1.json"], parse_float=lambda number: round(float(number), 3))
    for item in plate["bbox_objects"]:
        del item["id"]
    found["plate"] = {key: value for key, value in plate.items() if key not in ("first_layer_time", "filament_colors")}
    found["filament sequence"] = json.loads(text["Metadata/filament_sequence.json"])
    settings = json.loads(text["Metadata/project_settings.config"])
    settings["filament_dev_value_count"] = [item for item in settings.get("filament_dev_value_count", []) if set(item.split(":")[1]) != set("1,")]
    settings["thumbnails"] = settings["thumbnails"].replace(" ", "")
    found.update({"setting " + key: value for key, value in settings.items()
                  if any(value) and key not in ("filament_colour", "filament_multi_colour", "filament_colour_type", "filament_ids")})
    return found


desktop, core = read(files[0], plate_number), read(files[1])
different = [key for key in {**desktop, **core} if desktop.get(key) != core.get(key)]
for key in different:
    print(f"{case}: {key}: desktop {desktop.get(key)}, core {core.get(key)}", file=sys.stderr)
if different or not core["checksum"]:
    sys.exit(f"{case}: DIFFERENT sliced 3MF")
print(f"{case}: same sliced 3MF, {len(core)} values")
