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

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets"
FACES = ROOT.parent / "front" / "public" / "assets" / "faces.png"
PLAYER = ROOT.parent / "front" / "public" / "models" / "player.glb"

HEAD_RGB = (244, 232, 212, 255)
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
    )
    png = png_bytes(im)
    s = 1 / 16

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


# -- the rigged player, from the old three.js client's model

# glTF is Y-up and the model faces +Z; sosh is Z-up and faces +X. (x, y, z)
# -> (z, x, y) is a rotation (120 degrees about (1, 1, 1)), so the rig needs
# no mirroring. Scaled to 1.45 tall, as the old cube avatar was, so what
# they carry (carry.lua, 1.5 up) rides just over their head.
PLAYER_SCALE = 0.7
PLAYER_ROT = (0.5, 0.5, 0.5, 0.5)  # that rotation as a quaternion, xyzw


def to_sosh(v, s=1.0):
    return (v[2] * s, v[0] * s, v[1] * s)


def quat_mul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (
        aw * bx + ax * bw + ay * bz - az * by,
        aw * by - ax * bz + ay * bw + az * bx,
        aw * bz + ax * by - ay * bx + az * bw,
        aw * bw - ax * bx - ay * by - az * bz,
    )


def srgb(c):
    """A linear vertex colour channel as an sRGB byte."""
    c = min(max(c, 0.0), 1.0)
    c = c * 12.92 if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055
    return round(c * 255)


class Glb:
    """A .glb's JSON and binary chunk, with accessors read and written in place."""

    SIZES = {5126: "f", 5123: "H", 5121: "B"}
    WIDTHS = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}

    def __init__(self, path):
        b = path.read_bytes()
        n = struct.unpack_from("<I", b, 12)[0]
        self.json = json.loads(b[20 : 20 + n])
        m = struct.unpack_from("<I", b, 20 + n)[0]
        self.bin = bytearray(b[28 + n : 28 + n + m])

    def _layout(self, i):
        a = self.json["accessors"][i]
        v = self.json["bufferViews"][a["bufferView"]]
        fmt = "<" + self.SIZES[a["componentType"]] * self.WIDTHS[a["type"]]
        stride = v.get("byteStride", struct.calcsize(fmt))
        return a, fmt, v.get("byteOffset", 0) + a.get("byteOffset", 0), stride

    def read(self, i):
        a, fmt, off, stride = self._layout(i)
        return [struct.unpack_from(fmt, self.bin, off + k * stride) for k in range(a["count"])]

    def write(self, i, rows):
        a, fmt, off, stride = self._layout(i)
        assert len(rows) == a["count"]
        for k, r in enumerate(rows):
            struct.pack_into(fmt, self.bin, off + k * stride, *r)

    def add_view(self, data):
        self.bin += b"\0" * (-len(self.bin) % 4)
        self.json["bufferViews"].append(
            {"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data)}
        )
        self.bin += data
        return len(self.json["bufferViews"]) - 1

    def save(self, path):
        self.bin += b"\0" * (-len(self.bin) % 4)
        self.json["buffers"] = [{"byteLength": len(self.bin)}]
        js = json.dumps(self.json, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        out = struct.pack("<III", 0x46546C67, 2, 28 + len(js) + len(self.bin))
        out += struct.pack("<II", len(js), 0x4E4F534A) + js
        out += struct.pack("<II", len(self.bin), 0x004E4942) + bytes(self.bin)
        path.write_bytes(out)


def player_model(src, dst):
    """Convert the old client's player.glb: Z-up facing +X, scaled, and its
    vertex colours (which the engine doesn't read) baked into a palette
    texture. Keeps the skin and the clips (idle, sit, carry).

    The rig is rotated and scaled at its root bone: every bone's translation
    scales, the root's rest pose and keys also rotate, and the inverse bind
    matrices follow so the skin still fits. Returns the head bone's rest
    position and the front of the head, for the face."""
    g = Glb(src)
    j = g.json
    s = PLAYER_SCALE
    prim = j["meshes"][0]["primitives"][0]
    attrs = prim["attributes"]

    pos = [to_sosh(p, s) for p in g.read(attrs["POSITION"])]
    g.write(attrs["POSITION"], pos)
    acc = j["accessors"][attrs["POSITION"]]
    acc["min"] = [min(c) for c in zip(*pos)]
    acc["max"] = [max(c) for c in zip(*pos)]
    g.write(attrs["NORMAL"], [to_sosh(n) for n in g.read(attrs["NORMAL"])])

    # Palette: one texel per distinct colour, each vertex at its texel's centre.
    colours = [tuple(srgb(c) for c in col[:3]) + (255,) for col in g.read(attrs.pop("COLOR_0"))]
    palette = sorted(set(colours))
    side = 1
    while side * side < len(palette):
        side *= 2
    im = Image.new("RGBA", (side, side), WHITE)
    uv_of = {}
    for i, c in enumerate(palette):
        x, y = i % side, i // side
        im.putpixel((x, y), c)
        uv_of[c] = ((x + 0.5) / side, (y + 0.5) / side)
    g.write(attrs["TEXCOORD_0"], [uv_of[c] for c in colours])
    view = g.add_view(png_bytes(im))
    j["images"] = [{"bufferView": view, "mimeType": "image/png"}]
    j["samplers"] = [{"magFilter": 9728, "minFilter": 9728}]
    j["textures"] = [{"source": 0, "sampler": 0}]
    j["materials"] = [{"name": "palette", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}]

    skin = j["skins"][0]
    joints = skin["joints"]
    parent = {c: i for i, n in enumerate(j["nodes"]) for c in n.get("children", [])}
    roots = [n for n in joints if parent.get(n) not in joints]
    assert len(roots) == 1, roots
    root = roots[0]

    def bone(node, t, r):
        """A bone's (translation, rotation) in the converted rig."""
        if node == root:
            return to_sosh(t, s), quat_mul(PLAYER_ROT, r)
        return tuple(c * s for c in t), r

    for n in joints:
        node = j["nodes"][n]
        t, r = bone(n, node.get("translation", (0, 0, 0)), node.get("rotation", (0, 0, 0, 1)))
        node["translation"] = list(t)
        node["rotation"] = list(r)

    # Each key: the same change as the bone's rest pose. Outputs are per
    # channel in Blender's exports; a shared one would be converted twice.
    seen = set()
    for anim in j["animations"]:
        for ch in anim["channels"]:
            n, path = ch["target"]["node"], ch["target"]["path"]
            out = anim["samplers"][ch["sampler"]]["output"]
            if path == "scale" or n not in joints:
                continue
            assert out not in seen, "shared animation output"
            seen.add(out)
            keys = g.read(out)
            if path == "translation":
                keys = [bone(n, k, (0, 0, 0, 1))[0] for k in keys]
            else:
                keys = [bone(n, (0, 0, 0), k)[1] for k in keys]
            g.write(out, keys)

    # Inverse bind: IBM' = D IBM D^-1 R^-1 for scale D and rotation R, so
    # (R D G D^-1)(IBM')(R D p) = R D (G IBM p). Column-major in glTF.
    def ibm(m):
        cols = [m[0:4], m[4:8], m[8:12], m[12:16]]
        # sosh x, y, z are glTF z, x, y, so column k of IBM R^-1 is IBM's
        # column for the glTF axis sosh axis k came from.
        cols = [cols[2], cols[0], cols[1], cols[3]]
        t = cols[3]
        cols[3] = (t[0] * s, t[1] * s, t[2] * s, t[3])
        return tuple(c for col in cols for c in col)

    ibms = skin["inverseBindMatrices"]
    g.write(ibms, [ibm(m) for m in g.read(ibms)])

    j["asset"]["generator"] = "sosh gen_assets.py from front/public/models/player.glb"
    g.save(dst)

    # where the face goes: the head bone at rest, and the front of the head
    ji = {n: i for i, n in enumerate(joints)}
    head = ji[next(n for n in joints if j["nodes"][n].get("name") == "head")]
    front = max(
        p[0]
        for p, jt, w in zip(pos, g.read(attrs["JOINTS_0"]), g.read(attrs["WEIGHTS_0"]))
        if any(jt[k] == head and w[k] > 0.5 for k in range(4))
    )
    # The bone's rest position: its inverse bind is rigid, [R | t], so the
    # bind pose is at -R^T t, and R^T's rows are the IBM's columns.
    m = g.read(ibms)[head]
    cols, t = [m[0:3], m[4:7], m[8:11]], m[12:15]
    head_pos = tuple(-sum(cols[r][k] * t[k] for k in range(3)) for r in range(3))
    return head_pos, front


# The old client's face plane: 0.6 square, centred 1.6 up (model units).
FACE_SIZE = 0.6
FACE_UP = 1.6


def face_quad(head_pos, front):
    """A square facing +X whose origin is the head bone at rest, so it goes
    where the bone is: the face on the front of the head, as the old client
    had it."""
    hx, hy, hz = head_pos
    x = front + 0.005 - hx
    zc = FACE_UP * PLAYER_SCALE - hz
    h = FACE_SIZE * PLAYER_SCALE / 2
    pos = [(x, -h, zc - h), (x, h, zc - h), (x, h, zc + h), (x, -h, zc + h)]
    uvs = [(0, 1), (1, 1), (1, 0), (0, 0)]
    # +X normal from the winding (counter-clockwise seen from the front)
    return pos, uvs, [0, 1, 2, 0, 2, 3]


def main():
    ASSETS.mkdir(parents=True, exist_ok=True)

    faces = Image.open(FACES).convert("RGBA")
    count = faces.width // 64
    head_pos, front = player_model(PLAYER, ASSETS / "player.glb")
    # the character creator's parts, cut from that rig
    import gen_character

    gen_character.build(Glb, ASSETS, ROOT / "scripts")
    pos, uvs, idx = face_quad(head_pos, front)
    for i in range(count):
        face = faces.crop((i * 64, 0, i * 64 + 64, 64))
        write_glb(ASSETS / f"face{i}.glb", pos, uvs, idx, png_bytes(face))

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
    head = Image.new("RGBA", (48, 48), HEAD_RGB)
    head.alpha_composite(faces.crop((5 * 64, 0, 6 * 64, 64)).resize((48, 48), Image.NEAREST))
    icon.alpha_composite(head, (8, 8))
    icon.save(ROOT / "icon.png")

    print(
        f"wrote the player, {count} faces, cow, sheep, the book, carrots, pots, furniture"
        f" and stations, ship tiles,"
        f" sea, land and ground tiles to {ASSETS}"
    )


if __name__ == "__main__":
    main()
