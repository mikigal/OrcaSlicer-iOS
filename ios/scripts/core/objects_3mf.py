#!/usr/bin/env python3
"""Replaces the models of a 3MF project by two objects that use all a project can say about single objects:

    objects_3mf.py IN OUT MODEL.obj

The first is the model, with settings and a filament of its own, a modifier, and a box that is cut out of it. The second is a cube
with painted filaments and supports, and other heights and settings for some of its layers. These are left out when the project has
a prime tower, which needs the same layers in all objects. IN needs two filaments. The places suit a plate of 256 x 256 mm.
"""
import json
import sys
import zipfile
from xml.sax.saxutils import quoteattr

source, target, model = sys.argv[1:]


def read_obj(path):
    points, triangles = [], []
    with open(path) as file:
        for line in file:
            kind, *values = line.split() or [""]
            if kind == "v":
                points.append([float(value) for value in values[:3]])
            elif kind == "f":
                corners = [int(value.split("/")[0]) - 1 for value in values]
                triangles += [(corners[0], corners[i], corners[i + 1]) for i in range(1, len(corners) - 1)]
    middle = [(min(axis) + max(axis)) / 2 for axis in zip(*points)] # as in files of the desktop app, which does this to each import
    return [[value - m for value, m in zip(point, middle)] for point in points], triangles


def box(size, middle):
    points = [[m + s * side for m, s, side in zip(middle, size, sides)]
              for sides in ((x, y, z) for z in (-0.5, 0.5) for y in (-0.5, 0.5) for x in (-0.5, 0.5))]
    faces = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
    return points, [triangle for a, b, c, d in faces for triangle in ((a, b, c), (a, c, d))]


def mesh(part_id, shape, paint):
    points, triangles = shape
    vertices = "".join('<vertex x="%.9g" y="%.9g" z="%.9g"/>' % tuple(point) for point in points)
    faces = "".join(f'<triangle v1="{a}" v2="{b}" v3="{c}"{paint.get(i, "")}/>' for i, (a, b, c) in enumerate(triangles))
    return f'<object id="{part_id}" type="model"><mesh><vertices>{vertices}</vertices><triangles>{faces}</triangles></mesh></object>'


def metadata(values):
    return "".join(f"<metadata key={quoteattr(key)} value={quoteattr(value)}/>" for key, value in values.items())


shape = read_obj(model)
width, depth, height = (max(axis) - min(axis) for axis in zip(*shape[0]))
turned = "0.866025404 0.5 0 -0.5 0.866025404 0 0 0 1"
objects = [ # name, place, settings, and the parts: type, settings, shape, painting
    ("model", f"{turned} 90 110 {height / 2:.9g}",
     {"extruder": "2", "wall_loops": "3", "outer_wall_speed": "90,90", "enable_support": "1", "support_type": "normal(auto)"},
     [("normal_part", {}, shape, {}),
      ("negative_part", {}, box((width / 5, depth * 2, height / 2), (0, 0, -height / 2)), {}),
      ("modifier_part", {"extruder": "1", "sparse_infill_density": "55%"}, box((width * 2, depth / 2, height * 2), (0, 0, height / 2)), {})]),
    ("painted cube", "1 0 0 0 1 0 0 0 1 180 130 10", {"extruder": "1", "sparse_infill_pattern": "gyroid"},
     [("normal_part", {"top_shell_layers": "7"}, box((20, 20, 20), (0, 0, 0)),
       {4: ' paint_color="8"', 7: ' paint_color="8"', 9: ' paint_supports="4"'})]), # 8 is the second filament, 4 wants supports
]
LAYERS = '<objects><object id="2"><range min_z="6" max_z="12"><option opt_key="extruder">0</option>' \
         '<option opt_key="layer_height">0.28</option><option opt_key="wall_loops">5</option></range></object></objects>'

meshes, composed, items, settings, instances, part_id = "", "", "", "", "", 0
for number, (name, place, own, parts) in enumerate(objects):
    object_id, components, described = 100 + number, "", ""
    for kind, part_own, part_shape, paint in parts:
        part_id += 1
        meshes += mesh(part_id, part_shape, paint)
        components += f'<component objectid="{part_id}"/>'
        described += f'<part id="{part_id}" subtype="{kind}">{metadata({"name": kind, **part_own})}</part>'
    composed += f'<object id="{object_id}" type="model"><components>{components}</components></object>'
    items += f'<item objectid="{object_id}" transform="{place}" printable="1"/>'
    settings += f'<object id="{object_id}">{metadata({"name": name, **own})}{described}</object>'
    instances += f'<model_instance>{metadata({"object_id": str(object_id), "instance_id": "0", "identify_id": str(200 + number)})}</model_instance>'

replaced = {
    "3D/3dmodel.model":
        '<model unit="millimeter" xml:lang="en-US" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02" '
        'xmlns:BambuStudio="http://schemas.bambulab.com/package/2021"><metadata name="Application">BambuStudio-02.05.05.00</metadata>'
        f'<metadata name="BambuStudio:3mfVersion">1</metadata><resources>{meshes}{composed}</resources><build>{items}</build></model>',
    "Metadata/model_settings.config":
        f'<config>{settings}<plate>{metadata({"plater_id": "1", "plater_name": "", "locked": "false"})}{instances}</plate></config>',
}
with zipfile.ZipFile(source) as archive, zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as output:
    if json.loads(archive.read("Metadata/project_settings.config"))["enable_prime_tower"] == "0":
        replaced["Metadata/layer_config_ranges.xml"] = LAYERS
    for entry in archive.infolist():
        if entry.filename not in replaced and not entry.filename.startswith("3D/"):
            output.writestr(entry, archive.read(entry.filename))
    for name, text in replaced.items():
        output.writestr(name, '<?xml version="1.0" encoding="UTF-8"?>\n' + text)
