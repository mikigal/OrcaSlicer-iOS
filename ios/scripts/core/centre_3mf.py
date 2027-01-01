#!/usr/bin/env python3
"""Moves the single object of a 3MF written by OrcaSlicer to an exact point: centre_3mf.py IN OUT X Y."""
import re
import sys
import zipfile

source, target = sys.argv[1:3]
centre = [float(value) for value in sys.argv[3:5]]

with zipfile.ZipFile(source) as archive, zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as output:
    settings = archive.read("Metadata/model_settings.config").decode()
    offset = [float(re.search(f'source_offset_{axis}" value="([^"]+)"', settings).group(1)) for axis in "xy"]

    def move(match):
        values = match.group(2).split()
        values[9:11] = [repr(c - o) for c, o in zip(centre, offset)]
        return match.group(1) + " ".join(values) + '"'

    for entry in archive.infolist():
        data = archive.read(entry.filename)
        if entry.filename == "3D/3dmodel.model":
            text, count = re.subn(r'(<item[^>]*transform=")([^"]*)"', move, data.decode())
            if count != 1:
                sys.exit(f"{source}: expected one object, found {count}")
            data = text.encode()
        output.writestr(entry, data)
