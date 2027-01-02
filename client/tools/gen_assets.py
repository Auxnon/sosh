#!/usr/bin/env python3
"""Generate the sosh client's models and textures into client/assets/.

Run from anywhere: `python3 client/tools/gen_assets.py`. Needs Pillow.

Why generated .glb files rather than `mod()` in Lua: on the web build Lua runs
in a worker and `mod()` has no route to the renderer there, while models in
assets/ are loaded on the main thread and work on both targets. Each model
embeds its own texture, because a model entity takes its texture from the
model it was made with.

World axes are Z-up (petrichor convention) and an avatar faces +X at rz=0.
"""

import io
import json
import math
import struct
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"

HEAD_RGB = (232, 183, 150, 255)
WHITE = (255, 255, 255, 255)


def png_bytes(im):
    buf = io.BytesIO()
    im.save(buf, format="PNG")
    return buf.getvalue()


def write_glb(path, positions, uvs, indices, png):
    """Minimal single-mesh, single-texture glTF 2.0 binary."""
    pos_b = b"".join(struct.pack("<3f", *p) for p in positions)
    uv_b = b"".join(struct.pack("<2f", *t) for t in uvs)
    idx_b = b"".join(struct.pack("<H", i) for i in indices)

    def pad(b):
        return b + b"\0" * (-len(b) % 4)

    parts = [pad(pos_b), pad(uv_b), pad(idx_b), pad(png)]
    offsets, o = [], 0
    for p in parts:
        offsets.append(o)
        o += len(p)
    binary = b"".join(parts)

    xs, ys, zs = zip(*positions)
    gltf = {
        "asset": {"version": "2.0", "generator": "sosh gen_assets.py"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [
            {
                "name": path.stem,
                "primitives": [
                    {
                        "attributes": {"POSITION": 0, "TEXCOORD_0": 1},
                        "indices": 2,
                        "material": 0,
                    }
                ],
            }
        ],
        "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}],
        "textures": [{"source": 0, "sampler": 0}],
        "samplers": [{"magFilter": 9728, "minFilter": 9728}],
        "images": [{"bufferView": 3, "mimeType": "image/png"}],
        "buffers": [{"byteLength": len(binary)}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": offsets[0], "byteLength": len(pos_b), "target": 34962},
            {"buffer": 0, "byteOffset": offsets[1], "byteLength": len(uv_b), "target": 34962},
            {"buffer": 0, "byteOffset": offsets[2], "byteLength": len(idx_b), "target": 34963},
            {"buffer": 0, "byteOffset": offsets[3], "byteLength": len(png)},
        ],
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": len(positions),
                "type": "VEC3",
                "min": [min(xs), min(ys), min(zs)],
                "max": [max(xs), max(ys), max(zs)],
            },
            {"bufferView": 1, "componentType": 5126, "count": len(uvs), "type": "VEC2"},
            {"bufferView": 2, "componentType": 5123, "count": len(indices), "type": "SCALAR"},
        ],
    }
    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(binary))
    out += struct.pack("<II", len(js), 0x4E4F534A) + js
    out += struct.pack("<II", len(binary), 0x004E4942) + binary
    path.write_bytes(out)


def write_skinned_glb(path, positions, uvs, indices, joints, bones, png):
    """One skinned mesh, one texture: `joints` gives each vertex its bone
    (an index into `bones`, weight 1), and `bones` is [(name, parent index
    or None, (x, y, z) translation from the parent)], parents first. The
    rig has no clips: the game turns the bones itself (`ent:bone`)."""
    pos_b = b"".join(struct.pack("<3f", *p) for p in positions)
    uv_b = b"".join(struct.pack("<2f", *t) for t in uvs)
    idx_b = b"".join(struct.pack("<H", i) for i in indices)
    jnt_b = b"".join(struct.pack("<4H", j, 0, 0, 0) for j in joints)
    wgt_b = b"".join(struct.pack("<4f", 1.0, 0.0, 0.0, 0.0) for _ in joints)
    # each bone's rest position in the model, for its inverse bind matrix
    # (bones only translate at rest, so it's the translation undone)
    world = []
    for name, parent, t in bones:
        base = world[parent] if parent is not None else (0.0, 0.0, 0.0)
        world.append(tuple(base[k] + t[k] for k in range(3)))
    ibm_b = b"".join(
        struct.pack("<16f", 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, -w[0], -w[1], -w[2], 1) for w in world
    )

    def pad(b):
        return b + b"\0" * (-len(b) % 4)

    parts = [pad(pos_b), pad(uv_b), pad(idx_b), pad(jnt_b), pad(wgt_b), pad(ibm_b), pad(png)]
    offsets, o = [], 0
    for p in parts:
        offsets.append(o)
        o += len(p)
    binary = b"".join(parts)
    raw = [pos_b, uv_b, idx_b, jnt_b, wgt_b, ibm_b, png]

    # node 0 the mesh, nodes 1.. the bones
    nodes = [{"mesh": 0, "skin": 0}]
    for i, (name, parent, t) in enumerate(bones):
        nodes.append({"name": name, "translation": list(t)})
    for i, (name, parent, t) in enumerate(bones):
        if parent is not None:
            nodes[parent + 1].setdefault("children", []).append(i + 1)
    roots = [i + 1 for i, b in enumerate(bones) if b[1] is None]

    xs, ys, zs = zip(*positions)
    views = []
    for k, b in enumerate(raw):
        v = {"buffer": 0, "byteOffset": offsets[k], "byteLength": len(b)}
        if k in (0, 1, 3, 4):
            v["target"] = 34962
        elif k == 2:
            v["target"] = 34963
        views.append(v)
    gltf = {
        "asset": {"version": "2.0", "generator": "sosh gen_assets.py"},
        "scene": 0,
        "scenes": [{"nodes": [0] + roots}],
        "nodes": nodes,
        "skins": [{"joints": [i + 1 for i in range(len(bones))], "inverseBindMatrices": 5}],
        "meshes": [
            {
                "name": path.stem,
                "primitives": [
                    {
                        "attributes": {"POSITION": 0, "TEXCOORD_0": 1, "JOINTS_0": 3, "WEIGHTS_0": 4},
                        "indices": 2,
                        "material": 0,
                    }
                ],
            }
        ],
        "materials": [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}],
        "textures": [{"source": 0, "sampler": 0}],
        "samplers": [{"magFilter": 9728, "minFilter": 9728}],
        "images": [{"bufferView": 6, "mimeType": "image/png"}],
        "buffers": [{"byteLength": len(binary)}],
        "bufferViews": views,
        "accessors": [
            {
                "bufferView": 0,
                "componentType": 5126,
                "count": len(positions),
                "type": "VEC3",
                "min": [min(xs), min(ys), min(zs)],
                "max": [max(xs), max(ys), max(zs)],
            },
            {"bufferView": 1, "componentType": 5126, "count": len(uvs), "type": "VEC2"},
            {"bufferView": 2, "componentType": 5123, "count": len(indices), "type": "SCALAR"},
            {"bufferView": 3, "componentType": 5123, "count": len(joints), "type": "VEC4"},
            {"bufferView": 4, "componentType": 5126, "count": len(joints), "type": "VEC4"},
            {"bufferView": 5, "componentType": 5126, "count": len(bones), "type": "MAT4"},
        ],
    }
    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(binary))
    out += struct.pack("<II", len(js), 0x4E4F534A) + js
    out += struct.pack("<II", len(binary), 0x004E4942) + binary
    path.write_bytes(out)


def frustum(bx, by, tx, ty, z0, z1, face_uv):
    """Box from z0 to z1, bottom half-extents (bx, by), top (tx, ty).

    face_uv(name) -> (u0, v0, u1, v1) picks each face's texture rect; glTF v
    runs top-down, so v0 is the top edge.
    """
    b = [(-bx, -by, z0), (bx, -by, z0), (bx, by, z0), (-bx, by, z0)]
    t = [(-tx, -ty, z1), (tx, -ty, z1), (tx, ty, z1), (-tx, ty, z1)]
    # Each face: corners listed top-left, top-right, bottom-right, bottom-left
    # as seen from outside.
    faces = {
        "front": [t[1], t[2], b[2], b[1]],  # +X, viewer's right is +Y
        "back": [t[3], t[0], b[0], b[3]],  # -X
        "left": [t[2], t[3], b[3], b[2]],  # +Y
        "right": [t[0], t[1], b[1], b[0]],  # -Y
        "top": [t[0], t[3], t[2], t[1]],
        "bottom": [b[1], b[2], b[3], b[0]],
    }
    pos, uv, idx = [], [], []
    for name, quad in faces.items():
        u0, v0, u1, v1 = face_uv(name)
        n = len(pos)
        pos += quad
        uv += [(u0, v0), (u1, v0), (u1, v1), (u0, v1)]
        # Two triangles, wound counter-clockwise from outside.
        idx += [n, n + 3, n + 2, n, n + 2, n + 1]
    return pos, uv, idx


def box(cx, cy, hx, hy, z0, z1, face_uv, top=None):
    """frustum() moved to (cx, cy); `top` gives a tapered top's half-extents."""
    tx, ty = top if top else (hx, hy)
    pos, uv, idx = frustum(hx, hy, tx, ty, z0, z1, face_uv)
    return [(x + cx, y + cy, z) for x, y, z in pos], uv, idx


def merge(*parts):
    """Several (pos, uv, idx) meshes as one."""
    pos, uv, idx = [], [], []
    for p, u, i in parts:
        n = len(pos)
        pos += p
        uv += u
        idx += [n + k for k in i]
    return pos, uv, idx


def rect(x0, y0, x1, y1, w, h):
    """Pixel rect of a w x h atlas as a face_uv for every face."""
    r = (x0 / w, y0 / h, x1 / w, y1 / h)
    return lambda n: r


def ring(cx, cy, z, r, n=8, turn=0.5, wobble=None):
    """n points round (cx, cy) at height z; `wobble(i)` scales each one's r."""
    out = []
    for i in range(n):
        a = (i + turn) * math.tau / n
        k = r * (wobble(i) if wobble else 1.0)
        out.append((cx + math.cos(a) * k, cy + math.sin(a) * k, z))
    return out


def lathe(rings, face_uv, cap_uv=None):
    """A closed skin over rings of as many points each, bottom to top, every
    side a flat face: tree trunks, crowns, rocks. A ring whose points all meet
    makes a tip. `cap_uv` textures the ends."""
    pos, uv, idx = [], [], []
    u0, v0, u1, v1 = face_uv("side")
    n = len(rings[0])
    for a, b in zip(rings, rings[1:]):
        for i in range(n):
            j = (i + 1) % n
            k = len(pos)
            pos += [b[i], b[j], a[j], a[i]]
            uv += [(u0, v0), (u1, v0), (u1, v1), (u0, v1)]
            idx += [k, k + 3, k + 2, k, k + 2, k + 1]
    c0, d0, c1, d1 = (cap_uv or face_uv)("top")
    for r, up in ((rings[0], False), (rings[-1], True)):
        k = len(pos)
        pos += r
        for i in range(n):
            a = i * math.tau / n
            uv.append(((c0 + c1) / 2 + math.cos(a) * (c1 - c0) / 2, (d0 + d1) / 2 + math.sin(a) * (d1 - d0) / 2))
        for i in range(1, n - 1):
            idx += [k, k + i, k + i + 1] if up else [k, k + i + 1, k + i]
    return pos, uv, idx


def moved(mesh, f):
    """A mesh with every point put through `f`."""
    pos, uv, idx = mesh
    return [f(*p) for p in pos], uv, idx


COW_WHITE = (240, 236, 228, 255)
COW_SPOT = (48, 42, 44, 255)
COW_PINK = (232, 164, 164, 255)
COW_HOOF = (70, 60, 56, 255)


def cow_texture():
    """32x16 atlas: spotted hide (0-15), snout pink (16-23, top), hoof
    (24-31, top), and the face (16-31, bottom)."""
    im = Image.new("RGBA", (32, 16), COW_WHITE)
    x = 29
    for _ in range(5):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        sx, sy = x % 13, (x >> 8) % 13
        for dx in range(4):
            for dy in range(3 + (x >> 16) % 2):
                if (dx, dy) not in ((0, 0), (3, 0)):
                    im.putpixel(((sx + dx) % 16, (sy + dy) % 16), COW_SPOT)
    for px in range(16, 24):
        for py in range(8):
            im.putpixel((px, py), COW_PINK)
    for px in range(24, 32):
        for py in range(8):
            im.putpixel((px, py), COW_HOOF)
    # face: eyes up top, a pink muzzle along the bottom with nostrils
    for px in (18, 19, 28, 29):
        im.putpixel((px, 10), COW_SPOT)
        im.putpixel((px, 11), COW_SPOT)
    for px in range(17, 31):
        for py in (13, 14, 15):
            im.putpixel((px, py), COW_PINK)
    im.putpixel((20, 14), (150, 90, 90, 255))
    im.putpixel((27, 14), (150, 90, 90, 255))
    return im


def cow_mesh():
    """Faces +X, feet at z = 0, about a block long."""
    W, H = 32, 16
    hide = rect(0, 0, 16, 16, W, H)
    hoof = rect(24, 0, 32, 8, W, H)
    pink = rect(16, 0, 24, 8, W, H)
    face = rect(16, 8, 32, 16, W, H)
    head_uv = lambda n: face(n) if n == "front" else hide(n)
    parts = [box(-0.05, 0.0, 0.5, 0.27, 0.45, 0.95, hide)]
    for lx in (-0.38, 0.3):
        for ly in (-0.16, 0.16):
            parts.append(box(lx, ly, 0.08, 0.08, 0.0, 0.47, hoof))
    parts.append(box(0.6, 0.0, 0.17, 0.19, 0.68, 1.08, head_uv))
    for ey in (-0.25, 0.25):
        parts.append(box(0.56, ey, 0.04, 0.07, 0.98, 1.04, pink))
    parts.append(box(-0.58, 0.0, 0.03, 0.03, 0.5, 0.88, hoof))  # tail
    return merge(*parts)


def crop_texture():
    """16x8: leafy green (0-7), carrot orange (8-15)."""
    im = Image.new("RGBA", (16, 8), (86, 170, 72, 255))
    for px in range(8):
        for py in range(8):
            if (px * 3 + py * 5) % 7 == 0:
                im.putpixel((px, py), (60, 138, 56, 255))
    for px in range(8, 16):
        for py in range(8):
            im.putpixel((px, py), (238, 132, 42, 255) if py % 3 else (214, 110, 32, 255))
    return im


def carrot_mesh(stage):
    """A 2x2 patch in one block cell, growing taller by stage; ripe (3)
    shows the orange tops."""
    leaf = rect(0, 0, 8, 8, 16, 8)
    orange = rect(8, 0, 16, 8, 16, 8)
    leaf_w = (0.04, 0.06, 0.08, 0.09)[stage]
    leaf_h = (0.1, 0.22, 0.36, 0.42)[stage]
    parts = []
    for ox in (-0.2, 0.2):
        for oy in (-0.2, 0.2):
            base = 0.0
            if stage == 3:
                parts.append(box(ox, oy, 0.08, 0.08, 0.0, 0.12, orange, top=(0.07, 0.07)))
                base = 0.12
            parts.append(box(ox, oy, leaf_w * 0.5, leaf_w * 0.5, base, base + leaf_h, leaf, top=(leaf_w, leaf_w)))
    return merge(*parts)


def pot_texture():
    """16x8: terracotta with a darker band (0-7), soil (8-15)."""
    im = Image.new("RGBA", (16, 8), (196, 104, 62, 255))
    for px in range(8):
        for py in (5, 6):
            im.putpixel((px, py), (164, 82, 48, 255))
    for px in range(8, 16):
        for py in range(8):
            im.putpixel((px, py), (74, 52, 38, 255) if (px + py * 3) % 4 else (58, 40, 30, 255))
    return im


def pot_mesh(cx, cy):
    """A clay pot most of a block high, centred on (cx, cy), base at z = 0.
    Every corner sits on a 1/16 step: the engine stores model vertices in
    sixteenths of a tile."""
    clay = rect(0, 0, 8, 8, 16, 8)
    soil = rect(8, 0, 16, 8, 16, 8)
    rim_uv = lambda n: soil(n) if n == "top" else clay(n)
    s = 1 / 16
    return merge(
        box(cx, cy, 4 * s, 4 * s, 0.0, 8 * s, clay, top=(6 * s, 6 * s)),
        box(cx, cy, 6 * s, 6 * s, 8 * s, 11 * s, clay, top=(4 * s, 4 * s)),
        box(cx, cy, 5 * s, 5 * s, 11 * s, 13 * s, rim_uv),
    )


# -- furniture, blueprints, airships and what lies below

# Swatch patterns, each 8x8: a base colour and a darker accent.
def swatch(kind, base, dark):
    im = Image.new("RGBA", (8, 8), base)
    for y in range(8):
        for x in range(8):
            c = None
            if kind == "plank" and y in (0, 4):
                c = dark
            elif kind == "drawer" and (x in (0, 7) or y in (0, 7)):
                c = dark
            elif kind == "drawer" and (x, y) in ((3, 3), (4, 3)):
                c = (214, 178, 92, 255)
            elif kind == "door" and (x in (0, 7) or y in (0, 7) or x == 4):
                c = dark
            elif kind == "door" and (x, y) in ((3, 4), (5, 4)):
                c = (214, 178, 92, 255)
            elif kind == "burlap" and (x + y) % 3 == 0:
                c = dark
            elif kind == "speckle" and (x * 5 + y * 3) % 7 == 0:
                c = dark
            elif kind == "latch" and 2 <= x <= 5 and 1 <= y <= 4:
                c = (214, 178, 92, 255) if (x, y) != (3, 3) else dark
            if c:
                im.putpixel((x, y), c)
    return im


def atlas(*swatches):
    """Swatches side by side; returns the image and uv(i) -> face_uv for swatch i."""
    im = Image.new("RGBA", (8 * len(swatches), 8))
    for i, sw in enumerate(swatches):
        im.paste(sw, (i * 8, 0))
    w = im.width
    # inset half a texel so nearest filtering never bleeds a neighbour in
    uv = lambda i: (lambda n: ((i * 8 + 0.5) / w, 0.5 / 8, (i * 8 + 7.5) / w, 7.5 / 8))
    return im, uv


WOOD = (168, 120, 72, 255)
WOOD_DK = (120, 84, 48, 255)
WOOD_RED = (150, 86, 60, 255)
WOOD_RED_DK = (104, 56, 40, 255)


def faced(front, rest):
    """Front (-Y, frustum's "right") one way, every other face another."""
    return lambda n: front(n) if n == "right" else rest(n)


def ring_texture(size, r0, r1, colour, dashes=0, dot=0.0):
    """A ring between radii r0 and r1 (shares of the half-size), cut out of
    clear: `dashes` gaps around it if any, and a centre dot of radius `dot`."""
    import math

    im = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    c = (size - 1) / 2
    for y in range(size):
        for x in range(size):
            dx = (x - c) / (size / 2)
            dy = (y - c) / (size / 2)
            r = math.hypot(dx, dy)
            on = r0 <= r <= r1 or r <= dot
            if on and dashes and r > dot:
                a = (math.atan2(dy, dx) / (2 * math.pi)) % 1
                on = (a * dashes) % 1 < 0.6
            if on:
                im.putpixel((x, y), colour)
    return im


def marker_models():
    """The walk tool's ground markers, flat at their origin (so scaling
    keeps them on the ground): `hover`, a dashed ring where a click would
    walk to, and `ping`, a solid ring with a dot where it was clicked
    (scripts/marker.lua places and animates both)."""
    h = 0.5
    z = 0.0
    pos = [(-h, -h, z), (h, -h, z), (h, h, z), (-h, h, z)]
    uvs = [(0, 1), (1, 1), (1, 0), (0, 0)]
    # both windings: seen from above whichever way the engine culls
    idx = [0, 1, 2, 0, 2, 3, 0, 2, 1, 0, 3, 2]
    hover = ring_texture(32, 0.72, 0.9, (255, 236, 160, 255), dashes=8)
    write_glb(ASSETS / "hover.glb", pos, uvs, idx, png_bytes(hover))
    ping = ring_texture(32, 0.7, 0.92, (255, 255, 255, 255), dot=0.16)
    write_glb(ASSETS / "ping.glb", pos, uvs, idx, png_bytes(ping))


def furniture_models():
    """Each piece drawn from its origin cell's centre at its base, along +x
    (width) and +y (depth), front facing -y: Sosh's footprint convention,
    so a model rotated by rot quarter turns covers the cells it takes."""
    mouth = swatch("plank", (176, 96, 72, 255), (136, 70, 54, 255))
    for y in range(3, 8):
        for x in range(2, 6):
            if (x, y) not in ((2, 3), (5, 3)):
                mouth.putpixel((x, y), ((255, 196, 84, 255), (244, 124, 44, 255))[(x + y) % 2])
    circle = swatch("speckle", (104, 110, 124, 255), (92, 98, 112, 255))
    for x, y in ((3, 0), (4, 0), (1, 1), (6, 1), (0, 3), (0, 4), (7, 3), (7, 4), (1, 6), (6, 6), (3, 7), (4, 7), (3, 3), (4, 4), (3, 5), (4, 2)):
        circle.putpixel((x, y), (96, 236, 226, 255))
    im, uv = atlas(
        swatch("plank", WOOD, WOOD_DK),  # 0
        swatch("drawer", WOOD, WOOD_DK),  # 1
        swatch("latch", WOOD, WOOD_DK),  # 2
        swatch("plank", WOOD_RED, WOOD_RED_DK),  # 3
        swatch("drawer", WOOD_RED, WOOD_RED_DK),  # 4
        swatch("door", WOOD_RED, WOOD_RED_DK),  # 5
        swatch("burlap", (190, 164, 112, 255), (160, 134, 86, 255)),  # 6
        swatch("plank", (196, 150, 98, 255), (150, 108, 64, 255)),  # 7
        swatch("burlap", (244, 236, 214, 255), (222, 210, 184, 255)),  # 8 linen
        swatch("burlap", (88, 128, 200, 255), (66, 102, 168, 255)),  # 9 blanket
        swatch("door", WOOD, WOOD_DK),  # 10
        swatch("burlap", (176, 112, 240, 255), (120, 72, 200, 255)),  # 11 hyper
        swatch("plank", (232, 196, 96, 255), (184, 148, 60, 255)),  # 12 brass
        swatch("burlap", (96, 220, 200, 255), (56, 168, 156, 255)),  # 13 way out
        swatch("speckle", (150, 156, 168, 255), (118, 124, 138, 255)),  # 14 steel
        swatch("burlap", (214, 150, 190, 255), (184, 116, 158, 255)),  # 15 yarn
        swatch("burlap", (228, 218, 240, 255), (200, 186, 224, 255)),  # 16 cloth
        swatch("burlap", (244, 240, 230, 255), (218, 212, 198, 255)),  # 17 wool
        mouth,  # 18 the kiln's
        swatch("plank", (176, 96, 72, 255), (136, 70, 54, 255)),  # 19 brick
        circle,  # 20 runes
    )
    png = png_bytes(im)
    s = 1 / 16

    def slant(foot, top, hx, hy, h):
        """A leg from `foot` to `top` (x, y), `h` high, all in sixteenths."""
        pos, u, idx = box(0, 0, hx * s, hy * s, 0.0, h * s, uv(0))
        lean = lambda a, b, z: (a + (b - a) * z / (h * s)) * s
        return [(x + lean(foot[0], top[0], z), y + lean(foot[1], top[1], z), z) for x, y, z in pos], u, idx

    def legs(x0, x1, y0, y1, z1, t):
        return [box(x, y, t, t, 0.0, z1, uv(0)) for x in (x0, x1) for y in (y0, y1)]

    models = {
        "chest": merge(
            box(0, 0, 7 * s, 5 * s, 0.0, 6 * s, faced(uv(1), uv(0))),
            box(0, 0, 7.5 * s, 5.5 * s, 6 * s, 10 * s, faced(uv(2), uv(0))),
        ),
        "drawer": merge(
            box(0, 0, 6 * s, 5 * s, 0.0, 6 * s, faced(uv(4), uv(3))),
            box(0, 0, 6 * s, 5 * s, 6 * s, 12 * s, faced(uv(4), uv(3))),
            box(0, 0, 6.5 * s, 5.5 * s, 12 * s, 13 * s, uv(3)),
        ),
        "dresser": merge(
            *[
                box(x, 0, 7.5 * s, 6 * s, z0, z0 + 5 * s, faced(uv(4), uv(3)))
                for x in (0.0, 1.0)
                for z0 in (1 * s, 6 * s, 11 * s)
            ],
            box(0.5, 0, 15.5 * s, 6.5 * s, 0.0, 1 * s, uv(3)),
            box(0.5, 0, 16 * s, 7 * s, 16 * s, 17 * s, uv(3)),
        ),
        "table": merge(
            box(0.5, 0, 15 * s, 7 * s, 11 * s, 13 * s, uv(7)),
            *legs(-6 * s, 1 + 6 * s, -5 * s, 5 * s, 11 * s, 1 * s),
        ),
        "stool": merge(
            box(0, 0, 5 * s, 5 * s, 7 * s, 9 * s, uv(7)),
            *legs(-4 * s, 4 * s, -4 * s, 4 * s, 7 * s, 0.75 * s),
        ),
        # seats: the sitter's height is SEATS in scripts/furniture.lua
        "chair": merge(
            box(0, 0, 6 * s, 6 * s, 7 * s, 9 * s, uv(7)),
            *legs(-5 * s, 5 * s, -5 * s, 5 * s, 7 * s, 1 * s),
            box(0, 5 * s, 5 * s, 1 * s, 15 * s, 19 * s, uv(7)),
            box(0, 5 * s, 4 * s, 0.6 * s, 11 * s, 13 * s, uv(7)),
            *[box(x, 5 * s, 1 * s, 1 * s, 9 * s, 20 * s, uv(0)) for x in (-5 * s, 5 * s)],
            box(0, -0.5 * s, 5 * s, 4.5 * s, 9 * s, 10 * s, uv(9)),
        ),
        "sofa": merge(
            box(0.5, 0, 15 * s, 6 * s, 2 * s, 6 * s, uv(9)),
            *legs(-6 * s, 1 + 6 * s, -5 * s, 5 * s, 2 * s, 1 * s),
            box(0.5, 5 * s, 15 * s, 2 * s, 6 * s, 17 * s, uv(9), top=(14.5 * s, 1.5 * s)),
            *[box(x, 0, 2 * s, 7 * s, 2 * s, 12 * s, uv(9)) for x in (-6 * s, 1 + 6 * s)],
            *[box(x, -1.5 * s, 5.6 * s, 5 * s, 6 * s, 9 * s, uv(8), top=(5.2 * s, 4.6 * s)) for x in (2 * s, 1 - 2 * s)],
        ),
        "bookshelf": merge(
            *[box(x, 0, 0.75 * s, 5 * s, 0.0, 30 * s, uv(3)) for x in (-7 * s, 7 * s)],
            *[box(0, 0, 7 * s, 5 * s, z * s, (z + 1) * s, uv(3)) for z in (0, 10, 20, 30)],
            box(0, 4.5 * s, 7 * s, 0.5 * s, 0.0, 30 * s, uv(3)),
            *[
                box((-5.4 + 1.8 * i) * s, (-1 + i % 2 * 0.8) * s, 0.8 * s, 3 * s, (z + 1) * s, (z + 6 + (i * 5 + z) % 3) * s,
                    uv((9, 15, 12, 13, 5, 16, 11)[(i + z // 5) % 7]))
                for z in (0, 10, 20)
                for i in range(7)
                if (i, z) not in ((6, 0), (3, 20))
            ],
        ),
        # a painting's easel: a tripod, two legs spread in front and one out
        # behind, meeting over the picture. The front ones go back 4 in 21, as
        # the picture on them does (PAINT_LEAN in scripts/paint.lua). Every
        # corner is on a whole sixteenth, where the engine puts them anyway
        "painting": merge(
            *[slant((x * 5.5, -0.5), (x * 0.5, 3.5), 0.5, 0.5, 21) for x in (-1, 1)],
            slant((0, 7.5), (0, 3.5), 1, 0.5, 21),
            box(0, 4 * s, 2 * s, 1 * s, 19 * s, 20 * s, uv(3)),
            box(0, -0.5 * s, 7 * s, 1.5 * s, 6 * s, 7 * s, uv(3)),
        ),
        # and what stands on it while it's blank (scripts/paint.lua)
        "canvas": merge(
            box(0, -0.5 * s, 8 * s, 0.5 * s, 0.0, 12 * s, uv(0)),
            box(0, -1.5 * s, 7 * s, 0.5 * s, 1 * s, 11 * s, uv(8)),
        ),
        "lamp": merge(
            lathe([ring(0, 0, z, r) for z, r in ((0, 4 * s), (1 * s, 4 * s), (2 * s, 1 * s), (20 * s, 1 * s))], uv(0)),
            lathe([ring(0, 0, z, r) for z, r in ((17 * s, 6 * s), (27 * s, 3.5 * s))], uv(8), uv(12)),
        ),
        "wardrobe": merge(
            box(0, 0, 7 * s, 6 * s, 0.0, 30 * s, faced(uv(5), uv(3))),
            box(0, 0, 7.5 * s, 6.5 * s, 30 * s, 31 * s, uv(3)),
        ),
        # a pinned message: a board on a post, its face to the front
        "sign": merge(
            box(0, 0, 1 * s, 1 * s, 0.0, 8 * s, uv(0)),
            box(0, 0, 7 * s, 1 * s, 8 * s, 15 * s, uv(7)),
        ),
        # two cells along +y: the pillow and headboard at the far end, the
        # mattress top at 9/16 (BED_TOP in scripts/furniture.lua)
        "bed": merge(
            box(0, 0.5, 7 * s, 15.5 * s, 2 * s, 6 * s, uv(0)),
            *legs(-6 * s, 6 * s, -7 * s, 1 + 6 * s, 2 * s, 1 * s),
            box(0, 0.5, 6.5 * s, 15 * s, 6 * s, 9 * s, uv(8)),
            box(0, 0.3, 6.8 * s, 12 * s, 8 * s, 9.5 * s, uv(9)),
            box(0, 1 + 3 * s, 5 * s, 2.5 * s, 9 * s, 11 * s, uv(8)),
            box(0, 1 + 7 * s, 7.5 * s, 0.75 * s, 0.0, 16 * s, uv(0)),
        ),
        # a door on the cell's front edge; it swings to the side about the
        # cell's middle (Furn.swing)
        "door": merge(
            box(0, -6.5 * s, 7.5 * s, 1 * s, 0.0, 31 * s, faced(uv(10), uv(0))),
            box(5 * s, -8 * s, 0.75 * s, 0.75 * s, 14 * s, 16 * s, uv(12)),
        ),
        # a door into a room of its own: a brass frame round a violet glow
        "hyperdoor": merge(
            box(-7.5 * s, 0, 0.75 * s, 1.5 * s, 0.0, 32 * s, uv(12)),
            box(7.5 * s, 0, 0.75 * s, 1.5 * s, 0.0, 32 * s, uv(12)),
            box(0, 0, 8.25 * s, 1.5 * s, 30.5 * s, 32 * s, uv(12)),
            box(0, 0, 6.75 * s, 0.5 * s, 0.0, 30.5 * s, uv(11)),
        ),
        # its way back out, from inside the room
        "hyperexit": merge(
            box(-7.5 * s, 0, 0.75 * s, 1.5 * s, 0.0, 32 * s, uv(12)),
            box(7.5 * s, 0, 0.75 * s, 1.5 * s, 0.0, 32 * s, uv(12)),
            box(0, 0, 8.25 * s, 1.5 * s, 30.5 * s, 32 * s, uv(12)),
            box(0, 0, 6.75 * s, 0.5 * s, 0.0, 30.5 * s, uv(13)),
        ),
        # a bag of marbles (placeholder): a blue pouch tied with a brass cord,
        # a few marbles spilled out in front
        "marbles": merge(
            box(0, 0, 4 * s, 4 * s, 0.0, 5 * s, uv(9), top=(3 * s, 3 * s)),
            box(0, 0, 3 * s, 3 * s, 5 * s, 7 * s, uv(9), top=(1.2 * s, 1.2 * s)),
            box(0, 0, 1.4 * s, 1.4 * s, 7 * s, 7.6 * s, uv(12)),
            box(0, 0, 1.8 * s, 1.8 * s, 7.6 * s, 9 * s, uv(9)),
            box(-3 * s, -5.5 * s, 0.8 * s, 0.8 * s, 0.0, 1.6 * s, uv(11)),
            box(1.5 * s, -6 * s, 0.8 * s, 0.8 * s, 0.0, 1.6 * s, uv(13)),
            box(4 * s, -4.5 * s, 0.8 * s, 0.8 * s, 0.0, 1.6 * s, uv(12)),
        ),
        "sack": merge(
            box(0, 0, 5 * s, 5 * s, 0.0, 6 * s, uv(6), top=(4 * s, 4 * s)),
            box(0, 0, 4 * s, 4 * s, 6 * s, 9 * s, uv(6), top=(1.5 * s, 1.5 * s)),
            box(0, 0, 2 * s, 2 * s, 9 * s, 10 * s, uv(6)),
        ),
        # -- the crafting stations
        # the veneer: a stout block with a blade over it, a fresh sheet of
        # plank coming off
        "veneer": merge(
            box(0, 0, 6 * s, 5 * s, 0.0, 7 * s, faced(uv(4), uv(3))),
            box(0, 0, 5 * s, 4 * s, 7 * s, 8 * s, uv(7)),
            box(-5 * s, 0, 1 * s, 1 * s, 7 * s, 12 * s, uv(14)),
            box(5 * s, 0, 1 * s, 1 * s, 7 * s, 12 * s, uv(14)),
            box(0, 0, 6 * s, 1 * s, 11 * s, 12 * s, uv(14)),
            box(0, -1 * s, 5 * s, 1 * s, 9 * s, 10 * s, uv(14)),
        ),
        # the bench: two cells long, a vice at its right end, a saw on top
        # and a rack of tools along the back
        "bench": merge(
            box(0.5, 0, 15.5 * s, 6 * s, 11 * s, 13 * s, uv(0)),
            *legs(-6 * s, 1 + 6 * s, -5 * s, 5 * s, 11 * s, 1 * s),
            box(0.5, 0, 14 * s, 5 * s, 3 * s, 4 * s, uv(3)),
            box(1 + 4 * s, -7 * s, 2 * s, 1 * s, 9 * s, 14 * s, uv(14)),
            box(0.1, 1 * s, 4 * s, 2 * s, 13 * s, 14 * s, uv(14)),
            box(0.1 + 5 * s, 1 * s, 1 * s, 1 * s, 13 * s, 15 * s, uv(3)),
            box(0.5, 6 * s, 12 * s, 1 * s, 13 * s, 17 * s, uv(3)),
        ),
        # the spinning wheel: a wheel on an upright, the yarn on a bobbin
        "spinning_wheel": merge(
            box(0, 0, 6 * s, 3 * s, 2 * s, 4 * s, uv(3)),
            *legs(-5 * s, 5 * s, -2 * s, 2 * s, 2 * s, 1 * s),
            box(1 * s, 0, 1 * s, 1 * s, 4 * s, 10 * s, uv(0)),
            *[
                box(1 * s + 5 * s * c, 0, 1 * s, 1 * s, 10 * s + 5 * s * n - 1 * s, 10 * s + 5 * s * n + 1 * s, uv(0))
                for c, n in [(math.cos(a * math.pi / 5), math.sin(a * math.pi / 5)) for a in range(10)]
            ],
            box(1 * s, 0, 1 * s, 2 * s, 9 * s, 11 * s, uv(12)),
            box(-4 * s, 0, 1 * s, 1 * s, 4 * s, 9 * s, uv(0)),
            box(-4 * s, 0, 2 * s, 2 * s, 8 * s, 11 * s, uv(15)),
        ),
        # the kiln: a brick beehive with its fire showing, and a flue
        "kiln": merge(
            box(0, 0, 7 * s, 7 * s, 0.0, 3 * s, uv(14)),
            box(0, 0, 6.5 * s, 6.5 * s, 3 * s, 14 * s, faced(uv(18), uv(19))),
            box(0, 0, 6.5 * s, 6.5 * s, 14 * s, 20 * s, uv(19), top=(3 * s, 3 * s)),
            box(0, 0, 2.5 * s, 2.5 * s, 20 * s, 28 * s, uv(14)),
            box(0, 0, 3 * s, 3 * s, 27 * s, 29 * s, uv(19)),
        ),
        # the rune table: a slab on a stump of rock, a circle lit in its top
        "rune_table": merge(
            box(0, 0, 4 * s, 4 * s, 0.0, 9 * s, uv(14), top=(5 * s, 5 * s)),
            box(0, 0, 7 * s, 7 * s, 9 * s, 12 * s, uv(14)),
            box(0, 0, 5.5 * s, 5.5 * s, 12 * s, 12.5 * s, uv(20)),
            box(5 * s, 5 * s, 0.8 * s, 0.8 * s, 12 * s, 16 * s, uv(8)),
        ),
        # the loom: two cells wide and two high, cloth growing on its warp
        "loom": merge(
            *[box(x, y, 1 * s, 1 * s, 0.0, 30 * s, uv(0)) for x in (-6 * s, 1 + 6 * s) for y in (-5 * s, 5 * s)],
            box(0.5, -5 * s, 14 * s, 1 * s, 28 * s, 30 * s, uv(3)),
            box(0.5, 5 * s, 14 * s, 1 * s, 28 * s, 30 * s, uv(3)),
            box(0.5, -5 * s, 14 * s, 1 * s, 10 * s, 12 * s, uv(3)),
            box(0.5, -2 * s, 12 * s, 1 * s, 12 * s, 18 * s, uv(16)),
            *[box(x, -2 * s, 0.5 * s, 1 * s, 18 * s, 28 * s, uv(17)) for x in (-3 * s, 2 * s, 7 * s, 12 * s, 1 + 1 * s)],
            box(0.5, -3 * s, 13 * s, 1 * s, 20 * s, 21 * s, uv(14)),
            box(0.5, 6 * s, 10 * s, 3 * s, 6 * s, 8 * s, uv(0)),
        ),
        # -- things made, for the game to throw into the bag (item_*)
        "item_plank": box(0, 0, 6 * s, 2 * s, 0.0, 1 * s, uv(7)),
        "item_post": box(0, 0, 1 * s, 1 * s, 0.0, 8 * s, uv(0)),
        "item_wool": merge(
            box(0, 0, 3 * s, 3 * s, 0.0, 4 * s, uv(17), top=(2 * s, 2 * s)),
            box(2 * s, 1 * s, 2 * s, 2 * s, 0.0, 3 * s, uv(17), top=(1 * s, 1 * s)),
            box(-2 * s, -1 * s, 2 * s, 2 * s, 0.0, 3 * s, uv(17), top=(1 * s, 1 * s)),
        ),
        "item_yarn": merge(
            box(0, 0, 2 * s, 2 * s, 0.0, 1 * s, uv(15), top=(3 * s, 3 * s)),
            box(0, 0, 3 * s, 3 * s, 1 * s, 4 * s, uv(15)),
            box(0, 0, 3 * s, 3 * s, 4 * s, 5 * s, uv(15), top=(2 * s, 2 * s)),
        ),
        "item_cloth": merge(
            box(0, 0, 4 * s, 4 * s, 0.0, 1 * s, uv(16)),
            box(0, 1 * s, 4 * s, 3 * s, 1 * s, 2 * s, uv(16)),
        ),
    }
    for name, (pos, uvs, idx) in models.items():
        write_glb(ASSETS / f"{name}.glb", pos, uvs, idx, png)


def scaffold_model():
    """A blueprint's cell: a frame of poles on the cell's edges."""
    im, uv = atlas(swatch("plank", (210, 176, 120, 255), (170, 132, 82, 255)))
    t = 1 / 32
    parts = []
    for x in (-0.5 + t, 0.5 - t):
        for y in (-0.5 + t, 0.5 - t):
            parts.append(box(x, y, t, t, 0.0, 1.0, uv(0)))
    for z0 in (0.0, 1.0 - 2 * t):
        for y in (-0.5 + t, 0.5 - t):
            parts.append(box(0, y, 0.5, t, z0, z0 + 2 * t, uv(0)))
        for x in (-0.5 + t, 0.5 - t):
            parts.append(box(x, 0, t, 0.5, z0, z0 + 2 * t, uv(0)))
    pos, uvs, idx = merge(*parts)
    write_glb(ASSETS / "scaffold.glb", pos, uvs, idx, png_bytes(im))


# -- the crafting book (scripts/book.lua draws its pages)

# Its one texture, which the game redraws whole with tex("book", ...): four
# pages side by side (the left page, the right, and the two faces of the
# leaf that turns), then the leather and the page edges. Keep in step with
# BOOK_* in scripts/book.lua.
BOOK_TEX = (768, 240)
BOOK_PAGE = (176, 220)
BOOK_LEATHER = (704, 0, 736, 32)
BOOK_EDGE = (736, 0, 768, 32)


def book_texture():
    im = Image.new("RGBA", BOOK_TEX, (0, 0, 0, 255))
    pw, ph = BOOK_PAGE
    for i in range(4):
        for y in range(ph):
            for x in range(pw):
                c = (255, 244, 214, 255)
                if x in (0, pw - 1) or y in (0, ph - 1):
                    c = (201, 168, 106, 255)
                im.putpixel((i * pw + x, y), c)
    x0, y0, x1, y1 = BOOK_LEATHER
    for y in range(y0, y1):
        for x in range(x0, x1):
            dark = (x * 7 + y * 3) % 11 == 0
            im.putpixel((x, y), (96, 46, 32, 255) if dark else (122, 62, 42, 255))
    x0, y0, x1, y1 = BOOK_EDGE
    for y in range(y0, y1):
        for x in range(x0, x1):
            im.putpixel((x, y), (226, 212, 180, 255) if y % 3 == 0 else (246, 236, 210, 255))
    return im


def book_model():
    """An open book, lying flat at rest, its spine along y at x = 0 and its
    pages facing +z (the top of each page toward +y). Four bones:
    `spine`; `cover_l` and `cover_r`, hinged at the spine level with the
    pages, each carrying its cover and block of pages (`cover_r` turned
    -pi about y lays the right half over the left: shut); and `leaf`, a
    page with a face on each side that turns from the right (0) to the
    left (-pi). All on sixteenths, as the engine stores vertices."""
    s = 1 / 16
    tw, th = BOOK_TEX
    pw, ph = BOOK_PAGE
    W = 24 * s  # a page's width
    HH = 15 * s  # half a page's height
    T = 3 * s  # the pages' top
    inset = 0.5

    def region(x0, y0, x1, y1):
        return ((x0 + inset) / tw, (y0 + inset) / th, (x1 - inset) / tw, (y1 - inset) / th)

    leather = region(*BOOK_LEATHER)
    edge = region(*BOOK_EDGE)

    def page(i):
        return region(i * pw, 0, (i + 1) * pw, ph)

    pos, uv, idx, jnt = [], [], [], []

    def quad(corners, uvs, bone):
        n = len(pos)
        pos.extend(corners)
        uv.extend(uvs)
        jnt.extend([bone] * 4)
        idx.extend([n, n + 1, n + 2, n, n + 2, n + 3])

    def slab(x0, x1, y0, y1, z0, z1, side, bone, top=None, mirror=False):
        """A box; its top face shows `top` (u0, v0, u1, v1) the right way
        up seen from above (x right, +y up the page), mirrored in x if
        asked; every other face `side`."""
        u0, v0, u1, v1 = side

        def flat(c):
            quad(c, [(u0, v0), (u1, v0), (u1, v1), (u0, v1)], bone)

        if top is None:
            flat([(x0, y1, z1), (x1, y1, z1), (x1, y0, z1), (x0, y0, z1)])
        else:
            a0, b0, a1, b1 = top
            if mirror:
                a0, a1 = a1, a0
            quad([(x0, y1, z1), (x1, y1, z1), (x1, y0, z1), (x0, y0, z1)], [(a0, b0), (a1, b0), (a1, b1), (a0, b1)], bone)
        flat([(x0, y0, z0), (x1, y0, z0), (x1, y1, z0), (x0, y1, z0)])
        flat([(x0, y0, z1), (x1, y0, z1), (x1, y0, z0), (x0, y0, z0)])
        flat([(x1, y1, z1), (x0, y1, z1), (x0, y1, z0), (x1, y1, z0)])
        flat([(x0, y1, z1), (x0, y0, z1), (x0, y0, z0), (x0, y1, z0)])
        flat([(x1, y0, z1), (x1, y1, z1), (x1, y1, z0), (x1, y0, z0)])

    SPINE, LEFT, RIGHT, LEAF = 0, 1, 2, 3
    # the covers, a sixteenth bigger than the pages all round
    slab(-W - s, 0.0, -HH - s, HH + s, 0.0, s, leather, LEFT)
    slab(0.0, W + s, -HH - s, HH + s, 0.0, s, leather, RIGHT)
    # the blocks of pages, the left and right pages on top
    slab(-W, 0.0, -HH, HH, s, T, edge, LEFT, top=page(0))
    slab(0.0, W, -HH, HH, s, T, edge, RIGHT, top=page(1))
    # the spine's back, under the hinge
    slab(-s, s, -HH - s, HH + s, -s, 0.0, leather, SPINE)
    # the leaf: its front a sixteenth over the right page, its back on it
    # (the back reads mirrored, so turned over it reads as a left page)
    a0, b0, a1, b1 = page(2)
    quad([(0.0, HH, T + s), (W, HH, T + s), (W, -HH, T + s), (0.0, -HH, T + s)], [(a0, b0), (a1, b0), (a1, b1), (a0, b1)], LEAF)
    a0, b0, a1, b1 = page(3)
    quad([(0.0, HH, T), (W, HH, T), (W, -HH, T), (0.0, -HH, T)], [(a1, b0), (a0, b0), (a0, b1), (a1, b1)], LEAF)

    bones = [
        ("spine", None, (0.0, 0.0, 0.0)),
        ("cover_l", 0, (0.0, 0.0, T)),
        ("cover_r", 0, (0.0, 0.0, T)),
        ("leaf", 0, (0.0, 0.0, T + s / 2)),
    ]
    write_skinned_glb(ASSETS / "book.glb", pos, uv, idx, jnt, bones, png_bytes(book_texture()))


# -- sheep: woolly, and shorn

SHEEP_WOOL = (244, 240, 230, 255)
SHEEP_CURL = (218, 210, 194, 255)
SHEEP_FACE = (64, 58, 62, 255)
SHEEP_SKIN = (232, 196, 178, 255)
SHEEP_SKIN_DK = (206, 168, 150, 255)


def sheep_texture():
    """32x16: wool with curls (0-15), the dark face and legs (16-23, top),
    shorn skin (24-31, top), and the face (16-31, bottom)."""
    im = Image.new("RGBA", (32, 16), SHEEP_WOOL)
    for x in range(16):
        for y in range(16):
            if (x * 3 + y * 5) % 6 == 0 or (x + y * 2) % 7 == 0:
                im.putpixel((x, y), SHEEP_CURL)
    for x in range(16, 32):
        for y in range(16):
            im.putpixel((x, y), SHEEP_FACE)
    for x in range(24, 32):
        for y in range(8):
            im.putpixel((x, y), SHEEP_SKIN_DK if (x + y) % 4 == 0 else SHEEP_SKIN)
    # face: white eyes with dark pupils, a pale muzzle
    for px in (18, 19, 28, 29):
        im.putpixel((px, 10), (240, 236, 228, 255))
    for px in (19, 28):
        im.putpixel((px, 11), (20, 18, 20, 255))
    for px in range(21, 27):
        for py in (13, 14):
            im.putpixel((px, py), (120, 108, 110, 255))
    return im


def sheep_mesh(woolly):
    """Faces +X, feet at z = 0, a bit smaller than a cow. Woolly, the body is
    a fat fleece over the legs; shorn, it's a thin pink body, plainly bare."""
    W, H = 32, 16
    wool = rect(0, 0, 16, 16, W, H)
    dark = rect(16, 0, 24, 8, W, H)
    skin = rect(24, 0, 32, 8, W, H)
    face = rect(16, 8, 32, 16, W, H)
    head_uv = lambda n: face(n) if n == "front" else dark(n)
    parts = []
    for lx in (-0.24, 0.22):
        for ly in (-0.12, 0.12):
            parts.append(box(lx, ly, 0.05, 0.05, 0.0, 0.42, dark))
    if woolly:
        parts.append(box(-0.04, 0.0, 0.4, 0.3, 0.32, 0.86, wool, top=(0.34, 0.24)))
        parts.append(box(-0.04, 0.0, 0.3, 0.22, 0.86, 0.94, wool))
        parts.append(box(0.44, 0.0, 0.12, 0.12, 0.86, 0.98, wool))  # a tuft over the brow
    else:
        parts.append(box(-0.04, 0.0, 0.3, 0.15, 0.4, 0.7, skin, top=(0.27, 0.13)))
    parts.append(box(0.46, 0.0, 0.12, 0.12, 0.6, 0.9, head_uv))
    for ey in (-0.17, 0.17):
        parts.append(box(0.42, ey, 0.04, 0.06, 0.8, 0.86, dark))
    parts.append(box(-0.44, 0.0, 0.04, 0.04, 0.6, 0.76, wool if woolly else skin))
    return merge(*parts)


def wild_models():
    """The wilderness's animals (scripts/wild.lua): each faces +X, feet at
    z = 0, built on the engine's 1/16 steps."""
    s = 1 / 16

    def b(cx, cy, hx, hy, z0, z1, uv, top=None):
        t = (top[0] * s, top[1] * s) if top else None
        return box(cx * s, cy * s, hx * s, hy * s, z0 * s, z1 * s, uv, top=t)

    bone, bone_dk = (232, 220, 190, 255), (196, 178, 140, 255)

    # elk: taller than us, a dark neck and a rack of antlers
    im, uv = atlas(
        swatch("speckle", (142, 98, 62, 255), (122, 82, 52, 255)),
        swatch("speckle", (86, 58, 42, 255), (68, 46, 34, 255)),
        swatch("speckle", bone, bone_dk),
        eyes((86, 58, 42, 255), (240, 214, 120, 255)),
        swatch("speckle", (214, 190, 150, 255), (196, 170, 128, 255)),
    )
    parts = [b(-1, 0, 10, 5, 15, 25, uv(0), top=(9, 4)), b(-11, 0, 1, 3, 19, 24, uv(4))]
    for lx in (-8, 6):
        for ly in (-3, 3):
            parts.append(b(lx, ly, 1.5, 1.5, 0, 16, uv(1)))
    parts.append(b(10, 0, 3, 3, 19, 31, uv(1), top=(2, 2)))
    parts.append(b(14, 0, 5, 2, 28, 33, uv(1)))
    parts.append(b(12, 0, 2, 2.5, 29, 32, uv(3)))
    for side in (-1, 1):
        parts.append(b(10, side * 4, 1, 2, 32, 34, uv(1)))  # an ear
        parts.append(b(10, side * 5, 1, 4, 34, 36, uv(2)))  # antlers: out, then up
        parts.append(b(10, side * 8, 1, 1, 35, 43, uv(2)))
        parts.append(b(13, side * 7, 3, 1, 36, 38, uv(2)))
        parts.append(b(15, side * 7, 1, 1, 37, 42, uv(2)))
        parts.append(b(10, side * 5, 1, 1, 36, 40, uv(2)))
    save_model("elk", merge(*parts), im)

    # boar: low and wide, a bristling back and tusks
    im, uv = atlas(
        swatch("speckle", (92, 74, 66, 255), (70, 54, 50, 255)),
        swatch("speckle", (52, 40, 40, 255), (38, 30, 32, 255)),
        swatch("speckle", bone, bone_dk),
        eyes((92, 74, 66, 255), (230, 70, 50, 255)),
        swatch("speckle", (168, 116, 108, 255), (130, 84, 80, 255)),
    )
    parts = [b(-1, 0, 9, 5, 4, 14, uv(0), top=(8, 4)), b(-1, 0, 8, 1, 14, 17, uv(1), top=(6, 1))]
    for lx in (-7, 5):
        for ly in (-3, 3):
            parts.append(b(lx, ly, 1.5, 1.5, 0, 5, uv(1)))
    parts.append(b(10, 0, 4, 4, 5, 13, uv(3), top=(3, 3)))
    parts.append(b(15, 0, 2, 2, 5, 9, uv(4)))
    for side in (-1, 1):
        parts.append(b(14, side * 3, 1, 1, 6, 11, uv(2)))
        parts.append(b(8, side * 4, 1, 1, 12, 15, uv(1)))
    save_model("boar", merge(*parts), im)

    # serpent: coils behind, the neck reared, a flat head
    im, uv = atlas(
        swatch("speckle", (72, 118, 66, 255), (44, 84, 54, 255)),
        swatch("plank", (196, 190, 120, 255), (160, 150, 88, 255)),
        swatch("speckle", bone, bone_dk),
        eyes((72, 118, 66, 255), (250, 200, 40, 255)),
        swatch("speckle", (190, 50, 60, 255), (150, 34, 46, 255)),
    )
    parts = []
    # its body winds away behind, thinner and thinner
    winds = ((-2, 3, 5), (-9, 5, 5), (-15, 1, 4), (-20, -4, 4), (-26, -5, 3), (-31, -1, 3), (-35, 2, 2), (-39, 1, 1))
    for x, y, r in winds:
        parts.append(b(x, y, r, r, 0, r * 2, uv(0), top=(r - 0.5, r - 0.5)))
    belly = lambda n: uv(1)(n) if n == "front" else uv(0)(n)
    parts.append(b(3, 0, 4, 4, 0, 10, belly))
    parts.append(b(4, 0, 3, 3, 10, 20, belly))
    parts.append(b(8, 0, 6, 5, 20, 25, uv(3), top=(4, 4)))
    parts.append(b(16, 0, 3, 1, 20, 21, uv(4)))
    for side in (-1, 1):
        parts.append(b(13, side * 3, 1, 1, 16, 20, uv(2)))
    save_model("serpent", merge(*parts), im)

    # the great beast: four blocks high, all shoulder, horns and jaw
    im, uv = atlas(
        swatch("speckle", (50, 44, 58, 255), (34, 30, 42, 255)),
        swatch("speckle", (30, 26, 36, 255), (20, 18, 26, 255)),
        swatch("speckle", bone, bone_dk),
        eyes((50, 44, 58, 255), (255, 84, 32, 255)),
        swatch("speckle", (120, 34, 34, 255), (84, 22, 26, 255)),
        swatch("speckle", (84, 74, 66, 255), (62, 54, 50, 255)),
    )
    parts = [
        b(-14, 0, 18, 13, 20, 42, uv(0), top=(14, 11)),
        b(8, 0, 14, 18, 22, 54, uv(0), top=(11, 14)),
        b(4, 0, 16, 5, 52, 60, uv(5), top=(8, 3)),
        b(-36, 0, 6, 3, 28, 34, uv(1)),
        b(26, 0, 10, 10, 32, 50, uv(3), top=(8, 8)),
        b(36, 0, 6, 7, 34, 42, uv(0)),
        b(33, 0, 8, 7, 28, 33, uv(4)),
    ]
    for ly in (-14, 14):
        parts.append(b(12, ly, 6, 6, 0, 30, uv(1), top=(7, 7)))
        parts.append(b(16, ly, 8, 6, 0, 5, uv(5)))
    for ly in (-9, 9):
        parts.append(b(-22, ly, 5, 5, 0, 24, uv(1), top=(6, 6)))
        parts.append(b(-19, ly, 7, 5, 0, 4, uv(5)))
    for side in (-1, 1):
        parts.append(b(26, side * 13, 3, 5, 44, 50, uv(2)))
        parts.append(b(29, side * 17, 3, 3, 48, 60, uv(2), top=(2, 2)))
        parts.append(b(33, side * 17, 3, 2, 57, 62, uv(2), top=(2, 1)))
        for x in (33, 39):
            parts.append(b(x, side * 6, 1, 1, 32, 37, uv(2)))
    for x in (-24, -14, -4):
        parts.append(b(x, 0, 2, 2, 40, 50, uv(2), top=(0.5, 0.5)))
    save_model("great_beast", merge(*parts), im)


def china():
    """What the porcelain golem is painted with, 96x64: blue on white under a
    glaze, gold on the rims. Returns the image and the part of it, in texels,
    each piece of the golem is wrapped in."""
    white, shade = (246, 247, 250, 255), (224, 231, 243, 255)
    blue, pale, deep, gold = (44, 78, 168, 255), (126, 156, 216, 255), (26, 44, 110, 255), (222, 178, 76, 255)
    im = Image.new("RGBA", (96, 64), white)
    dot = lambda x, y, c: im.putpixel((x, y), c)

    def row(x0, x1, y, c, every=1, off=0):
        for x in range(x0, x1):
            if (x + off) % every == 0:
                dot(x, y, c)

    def flower(cx, cy, x0, x1):
        """A blossom with a pale middle, leaves either side; wraps."""
        for dx, dy, c in (
            (0, 0, gold), (1, 0, blue), (-1, 0, blue), (0, 1, blue), (0, -1, blue),
            (1, 1, pale), (-1, -1, pale), (1, -1, pale), (-1, 1, pale), (2, 0, blue), (-2, 0, blue), (0, 2, blue), (0, -2, blue),
        ):  # fmt: skip
            dot(x0 + (cx + dx - x0) % (x1 - x0), cy + dy, c)

    def vine(x0, x1, y, high, every):
        """A stem that winds along, a leaf at each bend."""
        for x in range(x0, x1):
            w = math.sin((x - x0) * math.tau / every)
            dot(x, y + round(w * high), blue)
            if abs(w) > 0.95:
                dot(x, y + round(w * (high + 1)), pale)
                dot(x, y + round(w * (high - 1)), pale)

    # the belly (0-64, 0-24), from its foot up
    belly = (0, 0, 64, 24)
    row(0, 64, 23, gold), row(0, 64, 21, blue), row(0, 64, 20, shade)
    row(0, 64, 19, blue, 4), row(0, 64, 18, pale, 4, 2)
    vine(0, 64, 11, 3, 16)
    for x in (4, 20, 36, 52):
        flower(x, 7, 0, 64), flower(x + 8, 14, 0, 64)
    row(0, 64, 3, blue), row(0, 64, 2, pale, 2), row(0, 64, 1, blue), row(0, 64, 0, gold)
    # the head (0-64, 24-48): a border under, sprigs over, its face left plain
    head = (0, 24, 64, 48)
    row(0, 64, 46, blue), row(0, 64, 44, pale, 2), row(0, 64, 43, blue)
    for x in (12, 22, 32, 42, 52):
        flower(x, 35, 0, 64)
        dot(x, 39, blue), dot(x, 40, blue), dot(x - 1, 39, pale), dot(x + 1, 40, pale)
    row(0, 64, 27, blue), row(0, 64, 25, gold)
    # the lid (64-96, 0-16), from its stem out over the edge to the middle
    lid = (64, 0, 96, 16)
    row(64, 96, 15, blue), row(64, 96, 12, blue, 4), row(64, 96, 11, pale, 4, 2)
    row(64, 96, 8, gold), row(64, 96, 7, gold)
    row(64, 96, 5, blue), row(64, 96, 4, pale, 2), row(64, 96, 2, blue, 4), row(64, 96, 0, gold)
    # the spout (64-96, 16-32), from the face out to its lip, then down inside
    spout = (64, 16, 96, 32)
    row(64, 96, 29, blue), row(64, 96, 27, pale, 4), row(64, 96, 26, blue, 4, 2), row(64, 96, 23, blue)
    row(64, 96, 21, gold), row(64, 96, 20, gold)
    for y in (16, 17, 18, 19):
        row(64, 96, y, (pale, blue, deep, deep)[19 - y])
    # a hole for an eye (64-80, 32-40): the china's cut edge, then the dark inside
    eye = (64, 32, 80, 40)
    for y, c in zip(range(32, 40), ((14, 18, 40, 255),) * 4 + ((96, 108, 140, 255), (150, 162, 192, 255), (196, 206, 226, 255), shade)):
        row(64, 80, y, c)
    # an arm and a leg (64-80 and 80-96, 40-56), a finger (80-96, 32-40)
    arm, leg, finger = (64, 40, 80, 56), (80, 40, 96, 56), (80, 32, 96, 40)
    row(64, 80, 54, blue), row(64, 80, 50, pale, 4), row(64, 80, 49, blue, 4, 2), row(64, 80, 48, pale, 4), row(64, 80, 43, blue), row(64, 80, 41, gold)
    row(80, 96, 55, gold), row(80, 96, 54, gold), row(80, 96, 52, blue), row(80, 96, 48, blue, 4), row(80, 96, 47, pale, 4, 2), row(80, 96, 46, blue, 4), row(80, 96, 42, blue)
    row(80, 96, 33, pale), row(80, 96, 32, blue)
    return im, dict(belly=belly, head=head, lid=lid, spout=spout, eye=eye, arm=arm, leg=leg, finger=finger)


def porcelain_golem():
    """Dinnerware that got up: a teapot of a head with its lid on and an open
    spout for a snout, on a round bowl of a belly, arms held out before it, on
    two tapered legs. Same scale and way round as the rest (`golem_models`)."""
    s = 4 / 16
    im, at = china()

    def pierced(quad, skin, r=1.15, deep=1.3):
        """The flat face `quad` with a hole in it, the china's thickness
        showing round its edge, and dark behind."""
        mix = lambda a, b, t: tuple(p + (q - p) * t for p, q in zip(a, b))
        half = lambda ps: [q for i in range(4) for q in (ps[i], mix(ps[i], ps[(i + 1) % 4], 0.5))]
        mid = lambda ps: tuple(sum(c) / 4 for c in zip(*ps))
        edge, edge_uv, c, c_uv = half(quad), half(skin), mid(quad), mid(skin)
        a, b = ([q - p for p, q in zip(quad[x], quad[y])] for x, y in ((0, 1), (0, 3)))
        # into the head: the way round is that of `spun`'s faces
        inward = (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
        d = math.sqrt(sum(x * x for x in inward))
        inward = [x / d * deep * s for x in inward]
        t = [r * s / math.dist(c, e) for e in edge]
        rim = [mix(c, e, w) for e, w in zip(edge, t)]
        rim_uv = [mix(c_uv, e, w) for e, w in zip(edge_uv, t)]
        back = [tuple(p + q for p, q in zip(x, inward)) for x in rim]
        u0, v0, u1, v1 = at["eye"]
        tex = lambda y: ((u0 + u1) / 2 / im.width, (v0 + y) / im.height)
        pos, uv, idx = [], [], []
        for i in range(8):
            j, m = (i + 1) % 8, len(pos)
            pos += [edge[i], edge[j], rim[j], rim[i], rim[i], rim[j], back[j], back[i]]
            uv += [edge_uv[i], edge_uv[j], rim_uv[j], rim_uv[i], tex(7.5), tex(7.5), tex(4.2), tex(4.2)]
            for f in (m, m + 4):
                idx += [f, f + 3, f + 2, f, f + 2, f + 1]
        m = len(pos)
        pos += back
        uv += [tex(1)] * 8
        for i in range(1, 7):
            idx += [m, m + i + 1, m + i]
        return pos, uv, idx

    def spun(rows, part, cx, cy, cz, n=12, along=False, tall=1.0, holes=()):
        """Turned on a wheel: `rows` of (along the axis, radius[, how far the
        middle is moved over, up]), painted once round with `part`, its foot
        on the first row. The axis is up, or `along` +X. `holes` are faces,
        (row, side), with a round hole cut through to the dark."""
        u0, v0, u1, v1 = at[part]
        rows = [tuple(r) + (0, 0)[: 4 - len(r)] for r in rows]
        far = [0.0]
        for a, b in zip(rows, rows[1:]):
            far.append(far[-1] + math.hypot(b[0] - a[0], b[1] - a[1]))
        rings = []
        for t, r, over, up in rows:
            pts = []
            for i in range(n):
                a = (i + 0.5) * math.tau / n
                p, q = math.cos(a) * r + over, math.sin(a) * r * tall + up
                x, y, z = (t, p, q) if along else (p, q, t)
                pts.append(((cx + x) * s, (cy + y) * s, (cz + z) * s))
            rings.append(pts)
        pos, uv, idx = [], [], []
        v = lambda d: (v1 - 0.1 - (v1 - v0 - 0.2) * d / far[-1]) / im.height
        for k in range(len(rings) - 1):
            for i in range(n):
                j, m = (i + 1) % n, len(pos)
                quad = [rings[k + 1][i], rings[k + 1][j], rings[k][j], rings[k][i]]
                ua, ub = ((u0 + 0.1 + (u1 - u0 - 0.2) * w / n) / im.width for w in (i, i + 1))
                skin = [(ua, v(far[k + 1])), (ub, v(far[k + 1])), (ub, v(far[k])), (ua, v(far[k]))]
                if (k, i) in holes:
                    hp, hu, hi = pierced(quad, skin)
                    pos += hp
                    uv += hu
                    idx += [m + h for h in hi]
                    continue
                pos += quad
                uv += skin
                idx += [m, m + 3, m + 2, m, m + 2, m + 1]
        return pos, uv, idx

    parts = [
        spun(((6.5, 0), (6.5, 3.5), (8, 5.6), (10.5, 6.5), (12.8, 5.9), (14.4, 4.2), (15.2, 2.1), (17.6, 1.9)), "belly", 0, 0, 0, 14),
        spun(((16.8, 0), (16.8, 3), (18, 5.4), (20.4, 6.6), (23.5, 6.6), (26.5, 5), (27.4, 2.6), (27.8, 1.8)), "head", 0, 0, 0, 14, holes=((4, 0), (4, 12))),
        # the lid: a stem, then out like a saucer
        spun(((27, 2.2), (29.2, 1.7), (29.8, 4), (30, 6.4), (30.8, 6.9), (31.7, 6.5), (32, 4), (32, 0)), "lid", -0.8, 0, 0, 14),
        # the spout: in at the waist, out to a lip, and back down inside it
        spun(((5, 2.8), (6.6, 2.5), (8.2, 1.9, 0, -0.1), (9.6, 2.3, 0, -0.3), (10.8, 3.8, 0, -0.6), (11.5, 4.4, 0, -0.7), (11.2, 3.4, 0, -0.6), (9.4, 1.4, 0, -0.3), (9.2, 0, 0, -0.3)), "spout", 0, 0, 21.9, 12, True),
    ]
    for y in (-1, 1):
        parts.append(spun(((4, 1.2), (7, 0.9), (9.2, 0.8, 0, 0.3), (10, 1.1, 0, 0.4), (10.7, 0.8, 0, 0.4), (10.8, 0, 0, 0.4)), "arm", 0, y * 3.8, 11.8, 8, True))
        # three fingers: one up, two out
        parts.append(spun(((0, 0.6), (1.3, 0.5), (1.9, 0)), "finger", 10.1, y * 3.8, 12.9, 6))
        for over in (-0.6, 0.6):
            parts.append(spun(((0, 0.5), (1.1, 0.5, over * 0.5, -0.3), (1.7, 0, over * 0.7, -0.5)), "finger", 10.4, y * 3.8 + over, 12.1, 6, True))
    save_model("golem_porcelain", merge(*parts), im)
    save_model("golem_porcelain_leg", spun(((0, 0), (0.3, 0.8), (3, 1.3), (6, 1.6), (8, 1.4), (8, 0)), "leg", 0, 0, 0, 8), im)


def golem_models():
    """Golems (scripts/golems.lua): each a body, arms and head and all, and
    one leg drawn from its hip down to z = 0, used for both. They face +X.
    Built four times too big (GOLEM_SCALE) and drawn at a quarter, as the
    engine keeps vertices to 1/16 of a block."""
    s = 4 / 16

    def b(cx, cy, hx, hy, z0, z1, uv, top=None):
        t = (top[0] * s, top[1] * s) if top else None
        return box(cx * s, cy * s, hx * s, hy * s, z0 * s, z1 * s, uv, top=t)

    def turned(rows, u, cx=0, cy=0, n=8):
        return lathe([ring(cx * s, cy * s, z * s, r * s, n) for z, r in rows], u)

    def rune(base, seam, glow, marks):
        """A brick with a rune lit in it."""
        im = swatch("plain", base, None)
        for i in range(8):
            im.putpixel((i, 7), seam)
            im.putpixel((7, i), seam)
        for x, y in marks:
            im.putpixel((x, y), glow)
        return im

    def bricks(base, seam):
        im = swatch("plain", base, None)
        for y in range(8):
            for x in range(8):
                if y in (3, 7) or (y < 3 and x == 3) or (3 < y < 7 and x == 7):
                    im.putpixel((x, y), seam)
        return im

    def face(skin, eye, rows=(3, 4)):
        im = skin.copy()
        for x in (1, 2, 5, 6):
            for y in rows:
                im.putpixel((x, y), eye)
        return im

    # the face that looks out along +X one way, the rest another
    look = lambda f, rest: (lambda n: f(n) if n == "front" else rest(n))

    # clay: a slumped lump with pebbles for eyes and turf for hair
    mud = noise_swatch(((134, 96, 70), (122, 86, 62), (146, 108, 80)), 91)
    im, uv = atlas(
        mud,
        noise_swatch(((96, 158, 66), (82, 142, 58), (112, 174, 76)), 93),
        swatch("plain", (44, 36, 34, 255), None),
        noise_swatch(((166, 124, 92), (154, 114, 84)), 95),
    )
    body = merge(
        turned(((5, 4.5), (8, 6.5), (13, 6), (16, 4)), uv(0)),
        turned(((15, 3.6), (18, 4.6), (21, 4), (22.5, 2)), uv(3), 0.8),
        *[b(x, y, 0.5, 0.5, 21.4, 21.4 + h, uv(1), top=(0.15, 0.15)) for x, y, h in ((0, 0, 4), (1.6, 1.2, 3), (-1.2, 1.4, 3.4), (1, -1.6, 3.2), (-1.4, -1, 2.6))],
        b(0.6, 0, 2.6, 2.6, 21, 22.6, uv(1), top=(1.8, 1.8)),
        b(5, -1.7, 0.7, 0.7, 18.2, 19.8, uv(2)),
        b(5, 1.7, 0.7, 0.7, 18.2, 19.4, uv(2)),
        *[turned(((4, 2.2), (7, 2.6), (13, 1.8), (14.5, 1)), uv(0), 0.6, y * 7.4, 6) for y in (-1, 1)],
    )
    save_model("golem_clay", body, im)
    save_model("golem_clay_leg", turned(((0, 2.8), (2, 2.6), (6.5, 2)), uv(0), 0, 0, 6), im)

    porcelain_golem()

    # stone: laid in courses, a rune lit in its chest and on each fist
    grey, seam, lit = (132, 136, 146, 255), (92, 96, 108, 255), (96, 236, 226, 255)
    sign = ((3, 0), (3, 1), (2, 2), (4, 2), (1, 3), (5, 3), (3, 3), (2, 4), (4, 4), (3, 5), (3, 6))
    im, uv = atlas(
        bricks(grey, seam),
        rune(grey, seam, lit, sign),
        face(swatch("speckle", (116, 120, 130, 255), (100, 104, 114, 255)), lit),
        swatch("speckle", (154, 158, 166, 255), (136, 140, 150, 255)),
        noise_swatch(((98, 140, 72), (84, 124, 64)), 97),
        rune(grey, seam, lit, ((2, 1), (4, 1), (3, 2), (3, 3), (2, 4), (4, 4))),
    )
    body = merge(
        b(0, 0, 4, 5.5, 8, 12, uv(0)),
        b(0, 0, 5.5, 7.5, 12, 24, look(uv(1), uv(0)), top=(5, 8.5)),
        b(0, 0, 5.6, 9, 24, 26, uv(3)),
        b(1.5, 0, 4, 4, 26, 32, look(uv(2), uv(3)), top=(3.6, 3.6)),
        b(-2, -5, 2.6, 3, 26, 26.7, uv(4)),
        *[b(0, y * 11.5, 3.2, 3, 19, 26, uv(3)) for y in (-1, 1)],
        *[b(0.3, y * 11.8, 2.4, 2.3, 13, 19, uv(0)) for y in (-1, 1)],
        *[b(0.8, y * 12, 3.3, 3, 7, 13, look(uv(5), uv(3))) for y in (-1, 1)],
    )
    save_model("golem_stone", body, im)
    save_model("golem_stone_leg", merge(b(0.6, 0, 3.6, 3, 0, 3, uv(3)), b(0, 0, 2.6, 2.5, 3, 9, uv(0))), im)

    # metal: a boiler on legs, riveted, a fire behind its visor
    iron, iron_dk, fire = (92, 98, 116, 255), (64, 68, 84, 255), (255, 150, 48, 255)
    rivets = swatch("plain", iron, None)
    for x, y in ((1, 1), (6, 1), (1, 6), (6, 6)):
        rivets.putpixel((x, y), (168, 176, 194, 255))
    for i in range(8):
        rivets.putpixel((i, 7), iron_dk)
    visor = swatch("plain", iron_dk, None)
    for x in range(1, 7):
        visor.putpixel((x, 3), fire)
        if x not in (3, 4):
            visor.putpixel((x, 4), (255, 206, 96, 255))
    grate = swatch("plain", iron_dk, None)
    for y in (1, 3, 5):
        for x in range(1, 7):
            grate.putpixel((x, y), fire)
    im, uv = atlas(rivets, visor, grate, swatch("plain", iron_dk, None), swatch("plank", (206, 166, 84, 255), (164, 126, 58, 255)))
    body = merge(
        b(0, 0, 3.6, 4.5, 9, 12, uv(3)),
        b(0, 0, 5, 6.5, 12, 24, look(uv(2), uv(0)), top=(5.5, 7.5)),
        b(0, 0, 5.8, 7.8, 24, 25.4, uv(4)),
        b(0, 0, 5.2, 6.7, 11.4, 12.6, uv(4)),
        b(0.8, 0, 3.8, 3.8, 25.4, 31, look(uv(1), uv(0))),
        b(0.8, 0, 4.2, 4.2, 31, 32, uv(4), top=(2, 2)),
        b(-4.5, 3.5, 1.2, 1.2, 25, 31, uv(3)),
        *[b(0, y * 10, 3.2, 2.4, 20, 26, uv(4), top=(2.4, 1.6)) for y in (-1, 1)],
        *[b(0, y * 10.2, 1.5, 1.5, 13, 20, uv(3)) for y in (-1, 1)],
        *[b(0.5, y * 10.4, 2.7, 2.3, 8, 13.5, uv(0)) for y in (-1, 1)],
    )
    save_model("golem_metal", body, im)
    save_model("golem_metal_leg", merge(b(0.8, 0, 3.4, 2.5, 0, 2.6, uv(0)), b(0, 0, 1.5, 1.5, 2.6, 10, uv(3))), im)


def noise_swatch(tones, seed):
    """8x8 of these tones, scattered."""
    im = Image.new("RGBA", (8, 8))
    x = seed
    for i in range(64):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        im.putpixel((i % 8, i // 8), tones[(x >> 12) % len(tones)] + (255,))
    return im


def bark_swatch(tones, seed, flecks=None):
    """Bark: streaks up and down, or with `flecks` pale with dark dashes
    across."""
    im = Image.new("RGBA", (8, 8))
    x = seed
    for px in range(8):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        for y in range(8):
            c = tones[((x >> 12) + (y // 3) * (px % 2)) % len(tones)]
            if flecks and (px * 3 + y * 5) % 11 == 0:
                c = flecks
            im.putpixel((px, y), c + (255,))
    return im


def wood_end():
    im = Image.new("RGBA", (8, 8))
    for x in range(8):
        for y in range(8):
            d = int(math.hypot(x - 3.5, y - 3.5))
            im.putpixel((x, y), ((206, 164, 110, 255), (176, 130, 82, 255))[d % 2])
    return im


def lumpy(seed, by=0.1):
    return lambda i: 1 - by + 2 * by * (((i * 7 + seed) * 2654435761 % 4096) / 4095)


def woods_models():
    """What stands and lies in the wilderness (scripts/woods.lua), eight-sided
    where it's round. Trunks are a block tall, stretched to size; a crown's
    origin is the top of its trunk."""
    s = 1 / 16
    oak = ((112, 80, 54), (96, 68, 46), (82, 57, 40))
    pine = ((104, 68, 52), (86, 56, 44), (70, 46, 38))
    birch = ((226, 220, 206), (212, 206, 192), (236, 232, 220))
    cherry = ((112, 74, 66), (94, 60, 56), (130, 90, 78))
    maple = ((124, 98, 76), (106, 82, 64), (90, 68, 54))
    stalk = ((240, 230, 210), (228, 216, 194), (248, 242, 226))
    for name, tones, flecks, r0, r1 in (
        ("oak", oak, None, 0.36, 0.27),
        ("pine", pine, None, 0.3, 0.2),
        ("birch", birch, (62, 56, 54), 0.24, 0.19),
        ("cherry", cherry, None, 0.28, 0.2),
        ("maple", maple, None, 0.32, 0.23),
        ("toadstool", stalk, None, 0.36, 0.26),
    ):
        im, uv = atlas(bark_swatch(tones, 5, flecks), wood_end())
        save_model(f"trunk_{name}", lathe([ring(0, 0, 0, r0), ring(0, 0, 1, r1)], uv(0), uv(1)), im)
        # its foot flares into the ground: a skirt of its own, as the trunk
        # is stretched
        foot = lathe([ring(0, 0, 0, r0 * 1.6, wobble=lumpy(3, 0.2)), ring(0, 0, 0.35, r0 * 1.02)], uv(0))
        save_model(f"root_{name}", foot, im)

    def blob(cx, cy, z, r, h, seed, u):
        # a clump of leaves: a rounded eight-sided lump
        k = lumpy(seed)
        rows = ((0, 0.45), (0.22, 0.92), (0.55, 1.0), (0.84, 0.66), (1, 0.18))
        return lathe([ring(cx, cy, z + h * a, r * b, turn=(seed % 4) / 4, wobble=k) for a, b in rows], u)

    im, uv = atlas(
        noise_swatch(((66, 108, 56), (78, 124, 62), (56, 94, 50), (92, 138, 68)), 11),
        noise_swatch(((84, 128, 62), (98, 144, 70), (72, 112, 56), (112, 156, 78)), 17),
    )
    crown = merge(
        blob(0, 0, -1.2, 1.75, 2.1, 1, uv(0)),
        blob(0.75, 0.5, -0.5, 1.15, 1.7, 2, uv(1)),
        blob(-0.7, 0.55, -0.35, 1.1, 1.6, 7, uv(0)),
        blob(0.05, -0.75, -0.3, 1.15, 1.75, 4, uv(1)),
    )
    save_model("crown_oak", crown, im)
    im, uv = atlas(
        noise_swatch(((36, 78, 60), (44, 92, 68), (30, 66, 54), (54, 104, 74)), 23),
        noise_swatch(((48, 96, 72), (58, 110, 80), (40, 84, 64), (66, 120, 86)), 29),
    )
    tiers = []
    for i, (z, r, h) in enumerate(((-3.4, 1.6, 1.9), (-2.3, 1.35, 1.8), (-1.2, 1.05, 1.7), (-0.2, 0.72, 1.7))):
        k = lumpy(i + 3, 0.08)
        tiers.append(
            lathe(
                [ring(0, 0, z, r * 0.8, turn=i / 2, wobble=k), ring(0, 0, z + 0.12, r, turn=i / 2, wobble=k), ring(0, 0, z + h, 0.04, turn=i / 2)],
                uv(i % 2),
            )
        )
    save_model("crown_pine", merge(*tiers), im)
    im, uv = atlas(
        noise_swatch(((150, 168, 74), (168, 184, 84), (132, 152, 66), (188, 196, 100)), 31),
        noise_swatch(((172, 182, 82), (190, 196, 96), (154, 168, 74), (206, 206, 116)), 37),
    )
    crown = merge(
        blob(0, 0, -2.0, 1.25, 1.9, 5, uv(0)),
        blob(0.3, 0.25, -0.9, 1.1, 1.7, 6, uv(1)),
        blob(-0.25, -0.2, 0.0, 0.8, 1.4, 9, uv(0)),
    )
    save_model("crown_birch", crown, im)

    # the islands' own: a cherry in blossom, spreading and flat-topped; a
    # maple turned, all points of fire; a toadstool as tall as either
    im, uv = atlas(
        noise_swatch(((246, 184, 206), (252, 204, 220), (236, 162, 190), (255, 226, 234)), 51),
        noise_swatch(((252, 208, 224), (255, 226, 236), (244, 186, 208), (255, 240, 244)), 53),
    )
    crown = merge(
        blob(0, 0, -0.7, 1.7, 1.5, 3, uv(0)),
        blob(1.05, 0.3, -0.45, 1.05, 1.2, 2, uv(1)),
        blob(-0.95, 0.6, -0.3, 1.0, 1.15, 7, uv(1)),
        blob(-0.2, -1.05, -0.4, 1.05, 1.15, 5, uv(0)),
        blob(0.15, 0.1, 0.3, 1.05, 1.0, 6, uv(1)),
    )
    save_model("crown_cherry", crown, im)
    im, uv = atlas(
        noise_swatch(((222, 122, 48), (234, 146, 58), (204, 96, 42), (242, 172, 72)), 55),
        noise_swatch(((208, 84, 44), (226, 110, 52), (188, 66, 40), (238, 146, 62)), 57),
    )
    crown = merge(
        blob(0, 0, -1.3, 1.55, 2.0, 8, uv(1)),
        blob(0.6, -0.4, -0.5, 1.15, 1.7, 2, uv(0)),
        blob(-0.6, 0.45, -0.2, 1.05, 1.6, 5, uv(0)),
        blob(0.05, 0.05, 0.6, 0.8, 1.35, 1, uv(1)),
    )
    save_model("crown_maple", crown, im)
    im, uv = atlas(
        noise_swatch(((206, 54, 48), (218, 66, 56), (194, 44, 42)), 59),
        noise_swatch(((244, 232, 212), (232, 218, 196)), 61),
    )
    k = lumpy(4, 0.05)
    cap = lathe([ring(0, 0, z, r, wobble=k) for z, r in ((-0.35, 1.45), (-0.2, 1.75), (0.25, 1.6), (0.7, 1.1), (0.95, 0.4))], uv(0), uv(0))
    gills = lathe([ring(0, 0, -0.12, 0.3), ring(0, 0, -0.42, 1.3, wobble=k)][::-1], uv(1), uv(1))
    spots = [
        lathe([ring(x, y, z, r, turn=0.2), ring(x * 1.04, y * 1.04, z + 0.12, r * 0.6, turn=0.2)], uv(1), uv(1))
        for x, y, z, r in ((0.1, 0.05, 0.88, 0.34), (0.95, 0.5, 0.5, 0.3), (-0.8, 0.75, 0.52, 0.34), (-0.7, -0.85, 0.46, 0.28), (0.55, -1.0, 0.5, 0.32), (1.35, -0.3, 0.2, 0.22), (-1.4, 0.0, 0.18, 0.24), (0.1, 1.38, 0.2, 0.22))
    ]
    save_model("crown_toadstool", merge(cap, gills, *spots), im)

    # a bush, one cell of thicket
    im, uv = atlas(
        noise_swatch(((54, 98, 52), (68, 114, 58), (44, 82, 46), (82, 130, 64)), 41),
        noise_swatch(((68, 112, 56), (82, 130, 64), (58, 98, 52), (96, 144, 72)), 43),
    )
    save_model(
        "bush",
        merge(blob(0, 0, -0.05, 0.6, 1.0, 1, uv(0)), blob(0.25, -0.22, -0.02, 0.36, 0.75, 6, uv(1)), blob(-0.28, 0.2, -0.02, 0.34, 0.66, 3, uv(1))),
        im,
    )

    # a block's length of fallen log, along x
    im, uv = atlas(
        bark_swatch(oak, 5),
        wood_end(),
        noise_swatch(((86, 122, 58), (98, 138, 64), (76, 108, 52)), 47),
    )
    lie = lambda x, y, z: (z - 0.5, x, y + 0.42)
    log = moved(lathe([ring(0, 0, 0, 0.44), ring(0, 0, 1, 0.44)], uv(0), uv(1)), lie)
    save_model("log", merge(log, box(0.05, 0.05, 0.3, 0.2, 0.78, 0.9, uv(2), top=(0.22, 0.12))), im)

    # a rock with a flat top to sit on (ROCK_TOP in scripts/woods.lua)
    im, uv = atlas(
        noise_swatch(((132, 136, 148), (120, 124, 136), (144, 148, 158)), 53),
        noise_swatch(((156, 160, 168), (148, 152, 162), (164, 168, 174), (112, 134, 92)), 59),
    )
    k = lumpy(4, 0.09)
    rock = lathe(
        [ring(0, 0, z, r, wobble=k) for z, r in ((-0.05, 0.5), (0.2, 0.56), (0.42, 0.5), (0.55, 0.38))], uv(0), uv(1)
    )
    save_model("rock", rock, im)

    # mushrooms: a clump of each kind
    pale = noise_swatch(((236, 226, 204), (224, 212, 188)), 61)

    def shroom(x, y, h, r, cap, u, stem=0.3):
        rows = {
            # cap profiles: (height over the stem's top, radius), in shares of r
            "dome": ((-0.15, 0.75), (0.0, 1.0), (0.4, 0.8), (0.65, 0.3)),
            "funnel": ((-0.7, 0.3), (0.05, 0.9), (0.2, 1.0), (0.1, 0.45)),
            "bell": ((-1.6, 0.8), (-1.5, 0.9), (-0.4, 0.7), (0.25, 0.15)),
        }[cap]
        return merge(
            lathe([ring(x, y, 0, r * stem * 1.25), ring(x, y, h, r * stem)], uv(0)),
            lathe([ring(x, y, h + r * a, r * b) for a, b in rows], u),
        )

    kinds = {
        # tones, profile, how thick a stem, and (x, y, height, radius) of each
        "chanterelle": (((240, 176, 60), (228, 158, 44), (248, 194, 88)), "funnel", 0.32,
                        ((0.0, 0.05, 0.24, 0.16), (0.2, -0.14, 0.17, 0.12), (-0.2, -0.12, 0.2, 0.13), (-0.08, 0.26, 0.14, 0.1))),
        "porcini": (((150, 94, 54), (134, 82, 48), (168, 110, 66)), "dome", 0.55,
                    ((0.0, 0.0, 0.26, 0.21), (0.25, 0.16, 0.16, 0.13))),
        "fly_agaric": (((206, 48, 40), (206, 48, 40), (190, 38, 36), (246, 238, 226)), "dome", 0.26,
                       ((-0.05, 0.0, 0.34, 0.2), (0.22, -0.18, 0.2, 0.13), (0.14, 0.24, 0.12, 0.09))),
        "ink_cap": (((226, 222, 214), (206, 200, 192), (92, 86, 92)), "bell", 0.24,
                    ((0.0, 0.0, 0.42, 0.13), (0.17, 0.12, 0.3, 0.1), (-0.16, 0.1, 0.34, 0.11), (0.04, -0.2, 0.24, 0.09))),
        "moonshroom": (((110, 190, 236), (140, 214, 246), (92, 164, 224)), "dome", 0.2,
                       ((0.0, 0.0, 0.3, 0.15), (0.2, 0.1, 0.2, 0.11), (-0.17, 0.14, 0.24, 0.12), (-0.05, -0.2, 0.15, 0.09))),
    }
    for i, (name, (tones, cap, stem, spots)) in enumerate(kinds.items()):
        im, uv = atlas(pale, noise_swatch(tones, 67 + i))
        save_model(name, merge(*[shroom(x, y, h, r, cap, uv(1), stem) for x, y, h, r in spots]), im)

    # a frog, bright enough to spot in the grass, and one in its aquarium
    im, uv = atlas(
        noise_swatch(((186, 232, 62), (200, 240, 84), (166, 214, 50)), 71),
        noise_swatch(((214, 220, 150), (202, 210, 138)), 73),
        swatch("plain", (30, 26, 30, 255), None),
        swatch("speckle", (150, 156, 168, 255), (118, 124, 138, 255)),
        noise_swatch(((92, 160, 200), (104, 172, 210)), 79),
        noise_swatch(((196, 178, 140), (176, 156, 118), (212, 196, 160)), 83),
        glass(),
        swatch("plain", (246, 128, 44, 255), None),
    )

    def frog(x, y, z):
        b = lambda cx, cy, hx, hy, z0, z1, u, top=None: box(
            x + cx * s, y + cy * s, hx * s, hy * s, z + z0 * s, z + z1 * s, u, top=(top[0] * s, top[1] * s) if top else None
        )
        parts = [
            b(-0.5, 0, 3, 2.2, 1, 3.6, uv(0), (2.2, 1.7)),
            b(0.4, 0, 2.4, 1.8, 0.6, 1.4, uv(1)),
            b(2.2, 0, 1.6, 1.9, 1.6, 4.2, uv(0), (1.1, 1.5)),
        ]
        for side in (-1, 1):
            parts.append(b(2, side * 1.3, 0.7, 0.7, 4, 5.3, uv(0)))
            parts.append(b(2.45, side * 1.45, 0.4, 0.5, 4.4, 5.1, uv(2)))
            parts.append(b(-1.8, side * 2.3, 1.7, 0.9, 0, 2.6, uv(0), (1.2, 0.6)))
            parts.append(b(-0.6, side * 3, 1.5, 0.6, 0, 0.7, uv(7)))
            parts.append(b(2.4, side * 2.1, 0.8, 0.6, 0, 1.6, uv(7)))
        return merge(*parts)

    save_model("frog", moved(frog(0, 0, 0), lambda x, y, z: (x * 1.3, y * 1.3, z * 1.3)), im)
    w = 7 * s
    posts = [box(x, y, 0.5 * s, 0.5 * s, 0, 13 * s, uv(3)) for x in (-w, w) for y in (-w, w)]
    rims = [
        r
        for z in (0, 12.4 * s)
        for r in (
            box(0, -w, 7.5 * s, 0.5 * s, z, z + 0.9 * s, uv(3)),
            box(0, w, 7.5 * s, 0.5 * s, z, z + 0.9 * s, uv(3)),
            box(-w, 0, 0.5 * s, 7.5 * s, z, z + 0.9 * s, uv(3)),
            box(w, 0, 0.5 * s, 7.5 * s, z, z + 0.9 * s, uv(3)),
        )
    ]
    tank = merge(
        *posts,
        *rims,
        box(0, 0, 6.6 * s, 6.6 * s, 0, 1.6 * s, uv(5)),
        box(0, 0, 6.7 * s, 6.7 * s, 1.6 * s, 3 * s, uv(4)),
        lathe([ring(0.5 * s, 0.5 * s, 1 * s, 4.4 * s), ring(0.5 * s, 0.5 * s, 4.4 * s, 3.8 * s)], uv(5)),
        *[box(x * s, y * s, 0.35 * s, 0.35 * s, 2 * s, z * s, uv(0)) for x, y, z in ((-5, 4, 10), (-4, 5, 8), (5, 5, 9))],
        moved(frog(0, 0, 0), lambda x, y, z: (y + 0.5 * s, -x + 0.5 * s, z + 4.4 * s)),
        box(0, 0, w, w, 0.9 * s, 12.4 * s, uv(6)),
    )
    save_model("aquarium", tank, im)

    # canvas, hung in the xz plane: a whole sheet, one cut corner to corner
    # (the free corner at +x, up), and a peak
    cloth = Image.new("RGBA", (32, 32))
    for y in range(32):
        for x in range(32):
            c = (240, 230, 206) if (x // 8) % 4 != 1 else (206, 92, 74)
            k = 0.95 if x % 8 == 0 else 1.0 - 0.03 * ((x * 5 + y * 3) % 3)
            cloth.putpixel((x, y), tuple(round(v * k) for v in c) + (255,))
    rope = Image.new("RGBA", (32, 4), (150, 112, 70, 255))
    im = Image.new("RGBA", (32, 36))
    im.paste(cloth, (0, 0))
    im.paste(rope, (0, 32))

    def sheet(corners, taut=()):
        """Both faces of a flat polygon ((x, z), counter-clockwise from -y),
        with a rope along the edges listed in `taut`."""
        t = 0.03
        uvs = lambda x, z: ((min(max(x + 0.5, 0.01), 0.99)), min(max(1 - z, 0.01), 0.99) * 32 / 36)
        pos, uv, idx = [], [], []
        for y, flip in ((-t, False), (t, True)):
            k = len(pos)
            pos += [(x, y, z) for x, z in corners]
            uv += [uvs(x, z) for x, z in corners]
            for i in range(1, len(corners) - 1):
                idx += [k, k + i + 1, k + i] if flip else [k, k + i, k + i + 1]
        parts = [(pos, uv, idx)]
        for a, b in taut:
            (x0, z0), (x1, z1) = corners[a], corners[b]
            dx, dz = x1 - x0, z1 - z0
            n = math.hypot(dx, dz)
            nx, nz = dz / n * 0.05, -dx / n * 0.05
            edge = box(0, 0, 0.05, 0.05, 0, n, lambda f: (0.02, 33 / 36, 0.98, 35 / 36))
            parts.append(moved(edge, lambda x, y, z, x0=x0, z0=z0, dx=dx, dz=dz, n=n, nx=nx, nz=nz: (x0 + dx * z / n + nx * x / 0.05, y, z0 + dz * z / n + nz * x / 0.05)))
        return merge(*parts)

    save_model("sail", sheet([(-0.5, 0), (0.5, 0), (0.5, 1), (-0.5, 1)]), im)
    save_model("sail_cut", sheet([(-0.5, 0), (0.5, 0), (-0.5, 1)], taut=((1, 2),)), im)
    save_model("sail_peak", sheet([(-0.5, 0), (0.5, 0), (0, 1)], taut=((1, 2), (0, 2))), im)


def glass():
    """A pane: clear but for a glint across it."""
    im = Image.new("RGBA", (8, 8), (0, 0, 0, 0))
    for x, y in ((1, 3), (2, 2), (3, 1), (2, 4), (3, 3), (4, 2)):
        im.putpixel((x, y), (226, 244, 250, 255))
    return im


def eyes(skin, glow):
    """A swatch of `skin` with two glowing eyes: on a head's front, and near
    enough on its sides."""
    im = Image.new("RGBA", (8, 8), skin)
    for x in (1, 6):
        im.putpixel((x, 2), glow)
        im.putpixel((x, 3), glow)
    for x in range(8):
        im.putpixel((x, 7), tuple(int(c * 0.7) for c in skin[:3]) + (255,))
    return im


def save_model(name, mesh, im):
    pos, uvs, idx = mesh
    write_glb(ASSETS / f"{name}.glb", pos, uvs, idx, png_bytes(im))


def below_model(name, base, speckle, seed):
    """What lies far below the islands: a wide flat grid at z = 0, its
    texture repeated once a cell (the engine has no wrapping UVs)."""
    tex = tile_texture(base, speckle, seed)
    cells, size = 24, 12.0
    half = cells * size / 2
    pos, uvs, idx = [], [], []
    for j in range(cells):
        for i in range(cells):
            x0, y0 = -half + i * size, -half + j * size
            n = len(pos)
            pos += [(x0, y0, 0.0), (x0 + size, y0, 0.0), (x0 + size, y0 + size, 0.0), (x0, y0 + size, 0.0)]
            uvs += [(0, 1), (1, 1), (1, 0), (0, 0)]
            idx += [n, n + 1, n + 2, n, n + 2, n + 3]
    write_glb(ASSETS / f"{name}.glb", pos, uvs, idx, png_bytes(tex))


def tile_texture(base, speckle, seed):
    """16x16 pixel-art ground tile: base colour with deterministic speckles."""
    im = Image.new("RGBA", (16, 16), base)
    x = seed
    for _ in range(18):
        x = (x * 1103515245 + 12345) & 0x7FFFFFFF
        im.putpixel((x % 16, (x >> 8) % 16), speckle)
    return im


def main():
    ASSETS.mkdir(parents=True, exist_ok=True)

    # the player: body, clothes, head, faces, hair and hats
    import gen_character

    gen_character.build(ASSETS, ROOT / "scripts")

    whole = lambda n: (0.0, 0.0, 1.0, 1.0)

    # the block tiles, ships' included (32x32)
    import gen_blocks

    gen_blocks.build(ASSETS)

    # Block cursor: an outline cube a touch larger than a block, so it shows
    # around the hovered block. Spans a block placed at (x, y, z): x/y centred,
    # z from the base (the world's tile convention, see scripts/blocks.lua).
    edge = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    for i in range(16):
        for t in (0, 15):
            edge.putpixel((i, t), (255, 236, 160, 255))
            edge.putpixel((t, i), (255, 236, 160, 255))
    pos, uvs, idx = frustum(0.52, 0.52, 0.52, 0.52, -0.02, 1.02, whole)
    write_glb(ASSETS / "cursor.glb", pos, uvs, idx, png_bytes(edge))
    # A blueprint's footprint before it's laid out: the cursor, in green.
    ghost = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    for i in range(16):
        for t in (0, 15):
            ghost.putpixel((i, t), (140, 236, 150, 255))
            ghost.putpixel((t, i), (140, 236, 150, 255))
    write_glb(ASSETS / "ghost.glb", pos, uvs, idx, png_bytes(ghost))

    marker_models()
    furniture_models()
    scaffold_model()
    below_model("sea", (54, 104, 160, 255), (78, 128, 184, 255), 23)
    below_model("land", (88, 120, 70, 255), (70, 98, 56, 255), 29)

    pos, uvs, idx = cow_mesh()
    write_glb(ASSETS / "cow.glb", pos, uvs, idx, png_bytes(cow_texture()))
    pos, uvs, idx = sheep_mesh(True)
    write_glb(ASSETS / "sheep.glb", pos, uvs, idx, png_bytes(sheep_texture()))
    pos, uvs, idx = sheep_mesh(False)
    write_glb(ASSETS / "sheep_shorn.glb", pos, uvs, idx, png_bytes(sheep_texture()))
    wild_models()
    golem_models()
    woods_models()
    book_model()
    for stage in range(4):
        pos, uvs, idx = carrot_mesh(stage)
        write_glb(ASSETS / f"carrot{stage}.glb", pos, uvs, idx, png_bytes(crop_texture()))

    # The pot block, drawn as an entity in its cell (blocks.lua) and when
    # carried.
    pos, uvs, idx = pot_mesh(0.0, 0.0)
    write_glb(ASSETS / "pot.glb", pos, uvs, idx, png_bytes(pot_texture()))

    # Cart icon (game root, required by `pack`): the smiling head on dusk blue.
    icon = Image.new("RGBA", (64, 64), (70, 110, 170, 255))
    ImageDraw.Draw(icon).ellipse((4, 7, 59, 58), fill=HEAD_RGB)
    smile = Image.open(ROOT / "faces" / "smirk.png").convert("RGBA").resize((64, 48), Image.NEAREST)
    icon.alpha_composite(smile, (0, 10))
    icon.save(ROOT / "icon.png")

    print(
        f"wrote the player, cow, sheep, the book, carrots, pots, furniture"
        f" and stations, ship tiles,"
        f" sea, land and ground tiles to {ASSETS}"
    )


if __name__ == "__main__":
    main()
