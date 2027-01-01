#!/usr/bin/env python3
"""Writes the small test models in ios/Engine/Fixtures/Models. Run it again only to change them."""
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


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    write_binary_stl(OUT / "cube-20mm.stl", box(20, 20, 20))
    write_binary_stl(OUT / "tower-20x20x200mm.stl", box(20, 20, 200))
    write_ascii_stl(OUT / "cylinder-ascii.stl", "cylinder", cylinder(10, 15))
    write_obj(OUT / "plate-40x30x4mm.obj", box(40, 30, 4))
    (OUT / "damaged.stl").write_bytes(b"\x00\x01not a model")
    print(f"Wrote models to {OUT}")


if __name__ == "__main__":
    sys.exit(main())
