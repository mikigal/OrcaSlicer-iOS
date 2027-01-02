#!/usr/bin/env python3
"""Writes the small test models in ios/Engine/Fixtures/Models. Run it again only to change them."""
import json
import math
import struct
import sys
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "Engine" / "Fixtures" / "Models"


def box(sx, sy, sz):
    v = [(x, y, z) for z in (0, sz) for y in (0, sy) for x in (0, sx)]
    quads = [(0, 2, 3, 1), (4, 5, 7, 6), (0, 1, 5, 4), (2, 6, 7, 3), (0, 4, 6, 2), (1, 3, 7, 5)]
    tris = [t for a, b, c, d in quads for t in ((a, b, c), (a, c, d))]
    return [tuple(v[i] for i in t) for t in tris]


def cylinder(r, h, n=48):
    tris = []
    for i in range(n):
        a0, a1 = 2 * math.pi * i / n, 2 * math.pi * (i + 1) / n
        p0 = (r + r * math.cos(a0), r + r * math.sin(a0))
        p1 = (r + r * math.cos(a1), r + r * math.sin(a1))
        c = (r, r)
        tris.append(((*c, 0), (*p1, 0), (*p0, 0)))
        tris.append(((*c, h), (*p0, h), (*p1, h)))
        tris.append(((*p0, 0), (*p1, 0), (*p1, h)))
        tris.append(((*p0, 0), (*p1, h), (*p0, h)))
    return tris


def normal(t):
    (ax, ay, az), (bx, by, bz), (cx, cy, cz) = t
    ux, uy, uz, vx, vy, vz = bx - ax, by - ay, bz - az, cx - ax, cy - ay, cz - az
    n = (uy * vz - uz * vy, uz * vx - ux * vz, ux * vy - uy * vx)
    length = math.sqrt(sum(c * c for c in n)) or 1
    return tuple(c / length for c in n)


def write_binary_stl(path, tris):
    with open(path, "wb") as f:
        f.write(b"test model".ljust(80, b"\0"))
        f.write(struct.pack("<I", len(tris)))
        for t in tris:
            f.write(struct.pack("<3f", *normal(t)))
            for p in t:
                f.write(struct.pack("<3f", *p))
            f.write(b"\0\0")


def write_ascii_stl(path, name, tris):
    lines = [f"solid {name}"]
    for t in tris:
        lines.append("  facet normal %.6f %.6f %.6f" % normal(t))
        lines.append("    outer loop")
        lines += ["      vertex %.4f %.4f %.4f" % p for p in t]
        lines += ["    endloop", "  endfacet"]
    lines.append(f"endsolid {name}")
    path.write_text("\n".join(lines) + "\n")


def write_obj(path, tris):
    index, verts, faces = {}, [], []
    for t in tris:
        face = []
        for p in t:
            if p not in index:
                index[p] = len(verts) + 1
                verts.append(p)
            face.append(index[p])
        faces.append(face)
    text = ["# test model"] + ["v %g %g %g" % v for v in verts] + ["f %d %d %d" % tuple(f) for f in faces]
    path.write_text("\n".join(text) + "\n")


def write_mock_project(path, tris):
    """What MockEngine writes in place of a 3MF file: here for an A1 mini, with two changed settings."""
    points, indices = {}, []
    for t in tris:
        for p in t:
            indices.append(points.setdefault((p[0] + 80, p[1] + 80, p[2]), len(points)))
    printer, process = "Bambu Lab A1 mini 0.4 nozzle", "0.12mm Fine @BBL A1M"
    project = {
        "printer": printer, "process": process, "filaments": ["Bambu PETG HF @BBL A1M"], "plateType": "Textured PEI Plate",
        "changes": {"printer": {printer: {"machine_end_gcode": "M104 S0\nM84"}}, "process": {process: {"wall_loops": "5"}}},
        "objects": [{"name": "cube-20mm.stl", "positions": [c for p in points for c in p], "indices": indices}],
        "picture": "none",
    }
    path.write_text("Written by MockEngine, not a 3MF file.\n" + json.dumps(project, indent=2, sort_keys=True) + "\n")


def write_mock_parts(path):
    """The same for an X1 Carbon, with what a project can say about its objects: two plates, parts, settings, painting."""
    def part(name, kind, corner, size, **own):
        points, indices = {}, []
        for t in box(*size):
            indices += [points.setdefault(tuple(a + b for a, b in zip(p, corner)), len(points)) for p in t]
        return {"name": name, "type": kind, "positions": [c for p in points for c in p], "indices": indices, "own": {"changes": {}, **own}}

    def thing(name, plate, parts, filament=0, changes=None, **more):
        positions, indices = [], []
        for p in parts:
            if p["type"] == "part":
                indices += [i + len(positions) // 3 for i in p["indices"]]
                positions += p["positions"]
        return {"name": name, "plate": plate, "positions": positions, "indices": indices, "parts": parts,
                "own": {"filament": filament, "changes": changes or {}}, **more}

    objects = [
        thing("Box", 1, [
            part("Left half", "part", (80, 110, 0), (20, 20, 20)),
            part("Right half", "part", (100, 110, 0), (20, 20, 20), filament=2),
            part("Dense middle", "modifier", (90, 105, 5), (20, 30, 10), filament=1,
                 changes={"sparse_infill_density": "60%", "sparse_infill_pattern": "gyroid"}),
            part("No supports here", "supportBlocker", (82, 112, 0), (8, 8, 5)),
        ], changes={"wall_loops": "4", "outer_wall_speed": ["60", "nil"]}, painted={"supports": {"0": 1, "1": 1}, "filaments": {"12": 2, "13": 2}},
            layerRanges=[{"from": 0, "to": 5, "own": {"changes": {"layer_height": "0.12"}}}]),
        thing("Lid", 1, [part("Lid", "part", (140, 110, 0), (40, 20, 4))]),
        thing("Lid", 2, [part("Lid", "part", (100, 110, 0), (40, 20, 4))], filament=1),
    ]
    project = {
        "printer": "Bambu Lab X1 Carbon 0.4 nozzle", "process": "0.20mm Standard @BBL X1C", "filaments": ["Bambu PLA Basic @BBL X1C"] * 3,
        "plateType": "Cool Plate", "changes": {}, "objects": objects, "plates": ["Box and lid", "Second lid"], "picture": "none",
    }
    path.write_text("Written by MockEngine, not a 3MF file.\n" + json.dumps(project, indent=2, sort_keys=True) + "\n")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    write_binary_stl(OUT / "cube-20mm.stl", box(20, 20, 20))
    write_binary_stl(OUT / "tower-20x20x200mm.stl", box(20, 20, 200))
    write_ascii_stl(OUT / "cylinder-ascii.stl", "cylinder", cylinder(10, 15))
    write_obj(OUT / "plate-40x30x4mm.obj", box(40, 30, 4))
    write_mock_project(OUT / "mock-project.3mf", box(20, 20, 20))
    write_mock_parts(OUT / "mock-parts.3mf")
    (OUT / "damaged.stl").write_bytes(b"\x00\x01not a model")
    print(f"Wrote models to {OUT}")


if __name__ == "__main__":
    sys.exit(main())
