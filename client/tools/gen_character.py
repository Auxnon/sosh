"""The player (scripts/character.lua): the rig, its clips and everything worn
on it, all made here:

  body.glb         the body without its head, white: tinted with the skin
                   colour. One unbroken skin (`Skin`), its weights blended
                   across every joint. Six-sided arms and legs; a hand is
                   flat, with its fingers drawn on, and a thumb
  cl_<name>.glb    clothes: the body's own faces, pushed out a little, with
                   the same skeleton, weights and clips, so they move as the
                   body does and stretch with it. White, tinted
  head.glb         the head and ears, rigid, origin at the head bone: the
                   engine keeps it there
  face_<name>.glb  one per picture in ../faces (draw_faces.py made the first
                   ones): the front of the head, just proud of it, wearing
                   that picture. A new face is a new PNG (and its name in the
                   server's Sosh.Character)
  hair_<name>.glb, hat_<name>.glb   rigid on the head too, white;
                   hair_<name>_under.glb is the hair left showing under a hat

Also writes scripts/character_rig.lua: the faces there are, and the bones'
rest translations for stretching with height, how tall the hats are.

World axes are Z-up and the rig faces +X, its left +Y, as everywhere in sosh.
Every bone's own axes: y along it, z forward (the head, spine and legs) or
forward of the arm; so x is the side a knee or an elbow bends about, + bending
it forward once the arm hangs. avatar.lua counts on this and on the names.
"""

import json
import math
import struct
from pathlib import Path

from PIL import Image, ImageDraw

WHITE = (255, 255, 255, 255)

# The engine keeps a vertex's place in whole 16ths of a block, far too coarse
# for a hand. So everything here is written this many times its size, and
# character.lua draws the body (and all that rides it) that much smaller.
UNIT = 16

# Bones whose rest translations scale with height
STRETCH = ["leg.l", "foot.l", "leg.r", "foot.r", "chest", "neck", "shoulder.l", "shoulder.r",
           "arm.l", "wrist.l", "hand.l", "arm.r", "wrist.r", "hand.r"]


def png_bytes(im):
    import io
    b = io.BytesIO()
    im.save(b, "PNG")
    return b.getvalue()


# -- glb writing

class Builder:
    """Accessors and buffer views packed into one binary."""

    def __init__(self):
        self.bin = bytearray()
        self.views = []
        self.accessors = []

    def view(self, data, target=None):
        self.bin += b"\0" * (-len(self.bin) % 4)
        v = {"buffer": 0, "byteOffset": len(self.bin), "byteLength": len(data)}
        if target:
            v["target"] = target
        self.views.append(v)
        self.bin += data
        return len(self.views) - 1

    def accessor(self, rows, ctype, atype, target=None, minmax=False):
        fmt = {5126: "f", 5123: "H", 5121: "B"}[ctype]
        width = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT4": 16}[atype]
        data = b"".join(
            struct.pack("<" + fmt * width, *(r if isinstance(r, (tuple, list)) else (r,))) for r in rows
        )
        a = {"bufferView": self.view(data, target), "componentType": ctype, "count": len(rows), "type": atype}
        if minmax:
            cols = list(zip(*rows))
            a["min"] = [min(c) for c in cols]
            a["max"] = [max(c) for c in cols]
        self.accessors.append(a)
        return len(self.accessors) - 1

    def glb(self, j):
        self.bin += b"\0" * (-len(self.bin) % 4)
        j["buffers"] = [{"byteLength": len(self.bin)}]
        j["bufferViews"] = self.views
        j["accessors"] = self.accessors
        js = json.dumps(j, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        out = struct.pack("<III", 0x46546C67, 2, 28 + len(js) + len(self.bin))
        out += struct.pack("<II", len(js), 0x4E4F534A) + js
        out += struct.pack("<II", len(self.bin), 0x004E4942) + bytes(self.bin)
        return out


def material(j, b, png):
    j["images"] = [{"bufferView": b.view(png), "mimeType": "image/png"}]
    j["samplers"] = [{"magFilter": 9728, "minFilter": 9728}]
    j["textures"] = [{"source": 0, "sampler": 0}]
    j["materials"] = [{"pbrMetallicRoughness": {"baseColorTexture": {"index": 0}}}]


def static_glb(path, pos, uvs, idx, png, normals=None):
    b = Builder()
    attrs = {"POSITION": b.accessor(pos, 5126, "VEC3", 34962, minmax=True),
             "TEXCOORD_0": b.accessor(uvs, 5126, "VEC2", 34962)}
    if normals:
        attrs["NORMAL"] = b.accessor(normals, 5126, "VEC3", 34962)
    ind = b.accessor(idx, 5123, "SCALAR", 34963)
    j = {"asset": {"version": "2.0", "generator": "sosh gen_character.py"},
         "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
         "meshes": [{"name": path.stem, "primitives": [{"attributes": attrs, "indices": ind, "material": 0}]}]}
    material(j, b, png)
    path.write_bytes(b.glb(j))


def skinned_glb(path, rig, mesh, png):
    """A glb with `rig`'s nodes, skin and clips and a new skinned mesh:
    `mesh` is (positions, normals, uvs, joints, weights, indices)."""
    src = rig.json
    j = {k: json.loads(json.dumps(src[k])) for k in ("asset", "scene", "scenes", "nodes", "skins", "animations")}
    j["asset"]["generator"] = "sosh gen_character.py"
    b = Builder()
    # the rig's own data: inverse binds, clip times and keys
    remap = {}

    def copy(i):
        if i not in remap:
            a = src["accessors"][i]
            rows = rig.read(i)
            remap[i] = b.accessor(rows, a["componentType"], a["type"], minmax="min" in a)
        return remap[i]

    for s in j["skins"]:
        s["inverseBindMatrices"] = copy(s["inverseBindMatrices"])
    for an in j["animations"]:
        for sm in an["samplers"]:
            sm["input"] = copy(sm["input"])
            sm["output"] = copy(sm["output"])

    pos, nrm, uvs, jts, wts, idx = mesh
    prim = {
        "attributes": {
            "POSITION": b.accessor(pos, 5126, "VEC3", 34962, minmax=True),
            "NORMAL": b.accessor(nrm, 5126, "VEC3", 34962),
            "TEXCOORD_0": b.accessor(uvs, 5126, "VEC2", 34962),
            "JOINTS_0": b.accessor(jts, 5121, "VEC4", 34962),
            "WEIGHTS_0": b.accessor(wts, 5126, "VEC4", 34962),
        },
        "indices": b.accessor(idx, 5123, "SCALAR", 34963),
        "material": 0,
    }
    j["meshes"] = [{"name": path.stem, "primitives": [prim]}]
    material(j, b, png)
    path.write_bytes(b.glb(j))


# -- the rig, standing with its arms halfway down: the shoulder's skin then has
# the least to turn, up or down

X, Y, Z = (1, 0, 0), (0, 1, 0), (0, 0, 1)
UP = (Y, Z, X)  # a bone's x, y, z in the world: along +z, forward +x
DOWN = ((0, -1, 0), (0, 0, -1), X)
LEFT = ((0, 0, -1), Y, X)
RIGHT = (Z, (0, -1, 0), X)
# All the body's measures are the owner's sketch's, its outline's middle taken
# as the skin, both sides averaged (422 of its pixels to a block).
HIP, KNEE, ANKLE = 0.415, 0.225, 0.06
SHOULDER = (0.0, 0.128, 0.786)
ARM_REST = 45  # degrees under straight out
ELBOW, WRIST = 0.16, 0.31  # along the arm


def leg_y(z):
    """How far out the middle of a leg is: they stand a little apart."""
    return 0.083 + (0.42 - z) * 0.07


def along(k, d, up=0.0, x=0.0):
    """A point `d` along the arm of side `k` (1 left, -1 right), `up` off it."""
    a = math.radians(ARM_REST)
    return (x, k * (SHOULDER[1] + d * math.cos(a) + up * math.sin(a)), SHOULDER[2] - d * math.sin(a) + up * math.cos(a))


def arm_axes(k):
    a = math.radians(ARM_REST)
    y = (0, k * math.cos(a), -math.sin(a))
    return ((y[1] * 0 - y[2] * 0, y[2] * 1 - y[0] * 0, y[0] * 0 - y[1] * 1), y, X)


CHEST_Z, NECK_Z, HEAD_Z = 0.6, 0.85, 0.93

BONES = [  # name, parent, where, axes
    ("root", None, (0, 0, 0.41), UP),
    ("tummy", "root", (0, 0, 0.44), UP),
    ("chest", "tummy", (0, 0, CHEST_Z), UP),
    ("neck", "chest", (0, 0, NECK_Z), UP),
    ("head", "neck", (0, 0, HEAD_Z), UP),
]
for side, k, out in (("l", 1, LEFT), ("r", -1, RIGHT)):
    BONES += [
        ("shoulder." + side, "chest", (0, 0.03 * k, SHOULDER[2]), out),
        ("arm." + side, "shoulder." + side, along(k, 0), arm_axes(k)),
        ("wrist." + side, "arm." + side, along(k, ELBOW), arm_axes(k)),
        ("hand." + side, "wrist." + side, along(k, WRIST), arm_axes(k)),
        ("waist." + side, "root", (0, 0.01 * k, HIP), out),
        ("calf." + side, "waist." + side, (0, leg_y(HIP) * k, HIP), DOWN),
        ("leg." + side, "calf." + side, (0, leg_y(KNEE) * k, KNEE), DOWN),
        ("foot." + side, "leg." + side, (0, leg_y(ANKLE) * k, ANKLE), DOWN),
    ]
JOINT = {b[0]: i for i, b in enumerate(BONES)}


def dot(a, b):
    return sum(p * q for p, q in zip(a, b))


def sub(a, b):
    return tuple(p - q for p, q in zip(a, b))


def cross(a, b):
    return (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])


def unit(v):
    n = math.sqrt(dot(v, v)) or 1.0
    return tuple(c / n for c in v)


def quat(cols):
    """The rotation (x, y, z, w) whose matrix has these columns."""
    (a, d, g), (b, e, h), (c, f, i) = cols
    w = a + e + i
    picks = [(w, 3), (a - e - i, 0), (e - a - i, 1), (i - a - e, 2)]
    t, k = max(picks)
    r = math.sqrt(t + 1) / 2
    q = 0.25 / r
    return {
        3: ((h - f) * q, (c - g) * q, (d - b) * q, r),
        0: (r, (b + d) * q, (c + g) * q, (h - f) * q),
        1: ((b + d) * q, r, (f + h) * q, (c - g) * q),
        2: ((c + g) * q, (f + h) * q, r, (d - b) * q),
    }[k]


def qmul(a, b):
    ax, ay, az, aw = a
    bx, by, bz, bw = b
    return (aw * bx + ax * bw + ay * bz - az * by, aw * by - ax * bz + ay * bw + az * bx,
            aw * bz + ax * by - ay * bx + az * bw, aw * bw - ax * bx - ay * by - az * bz)


def turn(x=0, y=0, z=0):
    """Degrees about a bone's own axes: x first, then y, then z."""
    q = (0, 0, 0, 1)
    for axis, deg in ((2, z), (1, y), (0, x)):
        h = math.radians(deg) / 2
        v = [0, 0, 0, math.cos(h)]
        v[axis] = math.sin(h)
        q = qmul(q, tuple(v))
    return q


# The clips: seconds, and each key's bone turns (degrees, from the rig at
# rest) with how far the hips move. Walking, emotes and the rest are bent on
# top of these by avatar.lua.
def both(name, x=0, y=0, z=0):
    """The same on both sides: y and z mirror, x doesn't. An arm's z is from
    straight out."""
    if name == "arm":
        z += ARM_REST
    return {name + ".l": (x, y, z), name + ".r": (x, -y, -z)}


def hanging(breath):
    return {**both("arm", 4, 0, -80 + 1.5 * breath), **both("wrist", 14 + 2 * breath),
            "chest": (1.2 * breath, 0, 0), "head": (-1.2 * breath, 0, 0)}


def sitting(breath):
    return {**both("calf", 92, -12), **both("leg", -9), **both("foot", 4),
            **both("arm", 30 + breath, 0, -74), **both("wrist", 26), "chest": (4 + 1.2 * breath, 0, 0),
            "head": (-3 - 1.2 * breath, 0, 0)}


def lying(breath):
    return {**both("arm", 0, 0, -62 + breath), **both("wrist", 10), **both("calf", 0, 0, 5),
            **both("foot", -20), "chest": (0.8 * breath, 0, 0)}


def carrying(breath):
    # it rides on the head; the arms only reach up either side to steady it
    return {**both("arm", 0, 0, 44 + breath), **both("wrist", 0, 0, 34), **both("hand", 0, 0, 14)}


SIT_DROP = HIP - 0.065
CLIPS = {
    "idle": [(t, hanging(b), 0) for t, b in ((0, 0), (0.7, 1), (1.4, 0), (2.1, -1), (2.8, 0))],
    "sit": [(t, sitting(b), -SIT_DROP) for t, b in ((0, 0), (0.7, 1), (1.4, 0), (2.1, -1), (2.8, 0))],
    "lie": [(t, lying(b), 0) for t, b in ((0, 0), (1, 1), (2, 0), (3, -1), (4, 0))],
    "carry": [(t, carrying(b), 0) for t, b in ((0, 0), (0.7, 2), (1.4, 0))],
}


class Rig:
    """The skeleton and clips as `skinned_glb` copies them."""

    def __init__(self):
        self.data = []
        accessors, self.rest, self.moves = [], {}, {}

        def put(rows, ctype, atype, minmax=False):
            self.data.append(rows)
            accessors.append({"componentType": ctype, "type": atype, **({"min": 0} if minmax else {})})
            return len(self.data) - 1

        at = {n: (p, ax) for n, _, p, ax in BONES}
        nodes = []
        for name, parent, p, axes in BONES:
            pp, pax = at[parent] if parent else ((0, 0, 0), (X, Y, Z))
            rel = sub(p, pp)
            node = {"name": name, "translation": [UNIT * dot(rel, a) for a in pax],
                    "rotation": list(quat([tuple(dot(c, a) for a in pax) for c in axes]))}
            kids = [JOINT[b[0]] for b in BONES if b[1] == name]
            if kids:
                node["children"] = kids
            nodes.append(node)
            self.moves[name] = node["translation"]
        ibms = []
        for _, _, p, ax in BONES:  # transposed axes, column-major
            m = []
            for c in range(3):
                m += [ax[0][c], ax[1][c], ax[2][c], 0]
            ibms.append(tuple(m + [-UNIT * dot(a, p) for a in ax] + [1]))
        anims = []
        for clip, keys in CLIPS.items():
            samplers, channels = [], []
            times = put([(k[0],) for k in keys], 5126, "SCALAR", True)
            # every bone in every clip, so none keeps the last one's turn
            for i, node in enumerate(nodes):
                rows = [qmul(tuple(node["rotation"]), turn(*k[1].get(node["name"], (0, 0, 0)))) for k in keys]
                channels.append({"sampler": len(samplers), "target": {"node": i, "path": "rotation"}})
                samplers.append({"input": times, "output": put(rows, 5126, "VEC4"), "interpolation": "LINEAR"})
            hip = nodes[0]["translation"]
            channels.append({"sampler": len(samplers), "target": {"node": 0, "path": "translation"}})
            samplers.append({"input": times, "interpolation": "LINEAR",
                             "output": put([(hip[0], hip[1], hip[2] + k[2] * UNIT) for k in keys], 5126, "VEC3")})
            anims.append({"name": clip, "samplers": samplers, "channels": channels})
        n = len(nodes)
        nodes += [{"name": "mesh", "mesh": 0, "skin": 0}, {"name": "player", "children": [0, n]}]
        self.json = {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [n + 1]}], "nodes": nodes,
                     "skins": [{"joints": list(range(n)), "inverseBindMatrices": put(ibms, 5126, "MAT4"), "skeleton": 0}],
                     "animations": anims, "accessors": accessors}

    def read(self, i):
        return self.data[i]


# -- meshes: triangles of (position, weights, uv), smoothed part by part

CLEAR = (0.5, 0.25)  # plain: coloured by `lit`


def lit(n):
    """Where on a texture's ramp (`ramp`) a surface facing `n` is: the
    world's light does most of the shading; this little, painted on for the
    body as it stands at rest, keeps it round where the sun doesn't reach."""
    s = 0.5 + 0.34 * n[2] + 0.16 * n[0]
    return (0.02 + 0.96 * min(max(s, 0), 1), 0.1)


def ramp(w=32, h=4):
    im = Image.new("RGBA", (w, h), WHITE)
    for x in range(w):
        t = x / (w - 1)
        # cooler in the shade
        c = tuple(round(lo + (255 - lo) * min(1, t * 1.25)) for lo in (222, 218, 228))
        for y in range(h if h < 16 else h // 2):
            im.putpixel((x, y), c + (255,))
    return im


class Mesh:
    def __init__(self):
        self.tris = []  # (three vertices, three normals)

    def add(self, tris, closed=True, smooth=True, keep=None):
        """A part, its faces turned outward (it has to be closed for that).
        `keep(centre)` False leaves a face out, after the smoothing."""
        vol = sum(dot(a[0], cross(b[0], c[0])) for a, b, c in tris)
        if closed and vol < 0:
            tris = [(a, c, b) for a, b, c in tris]
        key = lambda p: tuple(round(c, 5) for c in p)
        sums, flat = {}, []
        for a, b, c in tris:
            n = cross(sub(b[0], a[0]), sub(c[0], a[0]))
            flat.append(n)
            for v in (a, b, c):
                s = sums.setdefault(key(v[0]), [0, 0, 0])
                for i in range(3):
                    s[i] += n[i]
        for t, n in zip(tris, flat):
            if dot(n, n) < 1e-14:
                continue
            if keep and not keep(tuple(sum(v[0][i] for v in t) / 3 for i in range(3))):
                continue
            self.tris.append((t, [unit(sums[key(v[0])]) if smooth else unit(n) for v in t]))
        return self

    def rows(self):
        out, seen, idx = [], {}, []
        for t, ns in self.tris:
            for (p, w, uv), n in zip(t, ns):
                row = (tuple(c * UNIT for c in p), tuple(n), lit(n) if uv == CLEAR else uv, tuple(sorted(w.items())) if w else ())
                if row not in seen:
                    seen[row] = len(out)
                    out.append(row)
                idx.append(seen[row])
        return out, idx

    def skinned(self, path, rig, png):
        rows, idx = self.rows()
        jts, wts = [], []
        for _, _, _, w in rows:
            w = list(w) + [("root", 0.0)] * (4 - len(w))
            total = sum(x for _, x in w)
            jts.append(tuple(JOINT[n] for n, _ in w))
            wts.append(tuple(x / total for _, x in w))
        skinned_glb(path, rig, ([r[0] for r in rows], [r[1] for r in rows], [r[2] for r in rows], jts, wts, idx), png)

    def static(self, path, png):
        rows, idx = self.rows()
        static_glb(path, [r[0] for r in rows], [r[2] for r in rows], idx, png, [r[1] for r in rows])


def loft(rings):
    """Skin over rings of (position, weights, uv), all as long, with flat ends."""
    tris = []
    n = len(rings[0])
    for a, b in zip(rings, rings[1:]):
        for i in range(n):
            j = (i + 1) % n
            tris += [(a[i], a[j], b[j]), (a[i], b[j], b[i])]
    for ring, back in ((rings[0], True), (rings[-1], False)):
        mid = (tuple(sum(v[0][c] for v in ring) / n for c in range(3)), ring[0][1], ring[0][2])
        for i in range(n):
            j = (i + 1) % n
            tris.append((mid, ring[j], ring[i]) if back else (mid, ring[i], ring[j]))
    return tris


class Limb:
    """A tube along the body: stations of (centre, its two radii, weights),
    `u` and `v` the ways those radii point, `n` sides."""

    def __init__(self, u, v, n, stations, half=0.5):
        self.u, self.v, self.n, self.st, self.half = u, v, n, stations, half

    def ring(self, st, grow=0.0):
        c, ru, rv, w = st
        out = []
        for i in range(self.n):
            a = (i + self.half) * math.tau / self.n
            p = tuple(c[k] + self.u[k] * math.cos(a) * (ru + grow) + self.v[k] * math.sin(a) * (rv + grow) for k in range(3))
            out.append((p, w, CLEAR))
        return out

    def tris(self, first=0, last=None, grow=0.0, out=0.0):
        """From one station to another, grown; `out` lets its ends out too, so
        what's worn covers the limb's own ends."""
        st = list(self.st[first:last])
        if out:
            for i, j in ((0, 1), (-1, -2)):
                way = unit(sub(st[i][0], st[j][0]))
                st[i] = (tuple(c + d * out for c, d in zip(st[i][0], way)),) + st[i][1:]
        return loft([self.ring(s, grow) for s in st])


# -- the body: one skin

class Skin:
    """A closed surface: points (place, weights) and faces (their corners, and
    the part of the body they're on)."""

    def __init__(self):
        self.pts, self.faces = [], []

    def ring(self, places, weights):
        """Points, each with the weights, or its own if that's a list."""
        first = len(self.pts)
        each = weights if isinstance(weights, list) else [weights] * len(places)
        self.pts += list(zip(places, each))
        return list(range(first, len(self.pts)))

    def bridge(self, a, b, part):
        """Faces between two loops as long as each other."""
        for i in range(len(a)):
            j = (i + 1) % len(a)
            self.faces.append(([a[i], a[j], b[j], b[i]], part))

    def cap(self, loop, part):
        mid = tuple(sum(self.pts[v][0][c] for v in loop) / len(loop) for c in range(3))
        m = self.ring([mid], self.pts[loop[0]][1])[0]
        for i in range(len(loop)):
            self.faces.append(([loop[i], loop[(i + 1) % len(loop)], m], part))

    def done(self):
        """Every face turned the same way as its neighbours, and outward."""
        by_edge = {}
        for f, (c, _) in enumerate(self.faces):
            for i in range(len(c)):
                by_edge.setdefault(frozenset((c[i], c[(i + 1) % len(c)])), []).append(f)
        assert all(len(f) == 2 for f in by_edge.values()), "the skin has a hole"
        seen, todo = {0}, [0]
        while todo:
            c = self.faces[todo.pop()][0]
            for i in range(len(c)):
                a, b = c[i], c[(i + 1) % len(c)]
                for g in by_edge[frozenset((a, b))]:
                    if g in seen:
                        continue
                    d, part = self.faces[g]
                    if any(d[k] == a and d[(k + 1) % len(d)] == b for k in range(len(d))):
                        self.faces[g] = (d[::-1], part)
                    seen.add(g)
                    todo.append(g)
        assert len(seen) == len(self.faces), "the skin is in pieces"
        vol = sum(dot(self.pts[c[0]][0], cross(self.pts[c[i]][0], self.pts[c[i + 1]][0]))
                  for c, _ in self.faces for i in range(1, len(c) - 1))
        if vol < 0:
            self.faces = [(c[::-1], part) for c, part in self.faces]
        ns = [[0.0, 0.0, 0.0] for _ in self.pts]
        for c, _ in self.faces:
            for i in range(1, len(c) - 1):
                n = cross(sub(self.pts[c[i]][0], self.pts[c[0]][0]), sub(self.pts[c[i + 1]][0], self.pts[c[0]][0]))
                for v in (c[0], c[i], c[i + 1]):
                    for k in range(3):
                        ns[v][k] += n[k]
        self.normals = [unit(n) for n in ns]
        return self

    def mesh(self, parts=None, push=0.0, uv=None):
        """The faces on `parts` (all: None) pushed out along the normals, its
        open edges turned back in to the body."""
        m = Mesh()
        faces = [(c, part) for c, part in self.faces if parts is None or part in parts]
        at = lambda v, d: tuple(p + n * d for p, n in zip(self.pts[v][0], self.normals[v]))

        def add(corners, normals):
            for i in range(1, len(corners) - 1):
                k = (0, i, i + 1)
                m.tris.append((tuple(corners[j] for j in k), [normals[j] for j in k]))

        edges = set()
        for c, part in faces:
            add([(at(v, push), self.pts[v][1], uv(self.pts[v][0]) if uv and part == "hand" else CLEAR) for v in c],
                [self.normals[v] for v in c])
            edges |= {(c[i], c[(i + 1) % len(c)]) for i in range(len(c))}
        for a, b in edges:
            if (b, a) not in edges:
                w = self.pts[a][1], self.pts[b][1]
                q = [(at(b, push), w[1], CLEAR), (at(a, push), w[0], CLEAR), (at(a, -0.004), w[0], CLEAR), (at(b, -0.004), w[1], CLEAR)]
                n = unit(cross(sub(q[1][0], q[0][0]), sub(q[2][0], q[0][0])))
                add(q, [n] * 4)
        return m


def mix(**k):
    return {n.replace("_", "."): x for n, x in k.items()}


# the torso, feet end first: height, its two radii, weights
TORSO = [
    (0.45, 0.083, 0.138, mix(root=1)),
    (0.51, 0.08, 0.134, mix(root=0.45, tummy=0.55)),
    (0.6, 0.079, 0.13, mix(tummy=0.5, chest=0.5)),
    (0.722, 0.08, 0.126, mix(chest=1)),
    (0.834, 0.06, 0.108, mix(chest=1)),
    (0.848, 0.05, 0.066, mix(chest=0.9, neck=0.1)),
    (0.868, 0.045, 0.049, mix(neck=1)),
    (0.96, 0.044, 0.047, mix(neck=0.5, head=0.5)),
]
TORSO_PARTS = ["hips", "waist", "chest", "chest", "shoulders", "collar", "neck"]
ARM_LOW, ARM_HIGH = 3, 4  # the rings an arm grows out from between

# along the arm: how far, its radius, what the elbow (and shoulder) have of it
ARM = [
    (0.026, 0.054, {"chest": 0.15, "arm": 0.85}, "cap"),
    (0.085, 0.05, {"arm": 1}, "sleeve"),
    (0.13, 0.0475, {"arm": 0.85, "wrist": 0.15}, "upper"),
    (ELBOW, 0.0465, {"arm": 0.5, "wrist": 0.5}, "elbow"),
    (0.19, 0.0455, {"arm": 0.15, "wrist": 0.85}, "elbow"),
    (0.275, 0.042, {"wrist": 1}, "fore"),
    (WRIST, 0.04, {"wrist": 0.5, "hand": 0.5}, "cuff"),
]
# then the hand: how far, half its width, half its thickness
HAND = [(0.338, 0.05, 0.029), (0.373, 0.057, 0.027), (0.402, 0.054, 0.023), (0.424, 0.036, 0.014)]

# down the leg: height, how far forward, its two radii, weights
LEG = [
    (0.37, 0.0, 0.065, 0.057, {"root": 0.12, "calf": 0.88}, "seat"),
    (0.295, 0.0, 0.058, 0.055, {"calf": 1}, "thigh"),
    (0.25, 0.0, 0.054, 0.052, {"calf": 0.85, "leg": 0.15}, "knee"),
    (KNEE, 0.0, 0.053, 0.051, {"calf": 0.5, "leg": 0.5}, "knee"),
    (0.2, 0.0, 0.051, 0.049, {"calf": 0.15, "leg": 0.85}, "knee"),
    (0.135, 0.0, 0.047, 0.046, {"leg": 1}, "shin"),
    (0.075, 0.002, 0.043, 0.043, {"leg": 0.6, "foot": 0.4}, "ankle"),
    (0.054, 0.016, 0.058, 0.05, {"foot": 1}, "foot"),
    (0.024, 0.036, 0.088, 0.058, {"foot": 1}, "foot"),
    (0.0, 0.036, 0.084, 0.054, {"foot": 1}, "foot"),
]
SIDES = (("l", 1), ("r", -1))


def body_skin():
    skin = Skin()
    rings = []
    for i, (z, rx, ry, w) in enumerate(TORSO):
        places, weights = [], []
        for a in range(8):
            t = a * math.tau / 8
            y = math.sin(t)
            places.append((math.cos(t) * rx, y * ry, z))
            side = "l" if y > 0 else "r"
            mine = dict(w)
            # the skin round a joint goes some of the way with the limb
            give, limb = {0: (0.4, "calf."), ARM_LOW: (0.06, "arm."), ARM_HIGH: (0.35, "arm.")}.get(i, (0, ""))
            if give and abs(y) > 0.5:
                give *= 1 if abs(y) > 0.9 else 0.75
                mine = {**{n: x * (1 - give) for n, x in w.items()}, limb + side: give}
            weights.append(mine)
        rings.append(skin.ring(places, weights))
    for i, part in enumerate(TORSO_PARTS):
        for a in range(8):
            if i == ARM_LOW and a % 4 in (1, 2):
                continue  # an arm's here
            b = (a + 1) % 8
            skin.faces.append(([rings[i][a], rings[i][b], rings[i + 1][b], rings[i + 1][a]], part))
    skin.cap(rings[-1], "neck")
    crotch = skin.ring([(0.0, 0.0, 0.415)], mix(root=1))[0]

    for s, k in SIDES:
        bone = lambda w: {n if n in ("root", "chest") else f"{n}.{s}": x for n, x in w.items()}
        # the torso's corners on this side: front, out, back
        f, o, b = (1, 2, 3) if k > 0 else (7, 6, 5)

        lo, hi = rings[ARM_LOW], rings[ARM_HIGH]
        last = [hi[f], hi[o], hi[b], lo[b], lo[o], lo[f]]
        six = [math.radians(a) for a in (30, 90, 150, 210, 270, 330)]
        for d, r, w, part in ARM:
            # under the arm the skin stays more with the chest, so the armpit
            # closes without folding in on itself
            low = {"chest": 0.45, "arm": 0.55} if part == "cap" else w
            ring = skin.ring([along(k, d, math.sin(a) * r, math.cos(a) * r) for a in six],
                             [bone(w if a < math.pi else low) for a in six])
            skin.bridge(last, ring, part)
            last = ring
        for i, (d, wide, thick) in enumerate(HAND):
            # flat: wide forward and back, a low ridge down each side of it
            ring = skin.ring([along(k, d, math.sin(a) * thick, math.cos(a) / math.cos(six[0]) * wide) for a in six], {"hand." + s: 1})
            skin.bridge(last, ring, "hand")
            if i == 1:
                # the thumb grows from the front edge between the first two
                edge = [last[5], last[0], ring[0], ring[5]]
                skin.faces = [q for q in skin.faces if set(q[0]) != set(edge)]
                h = {"hand." + s: 1}
                for x, dd, half, thin in ((0.074, 0.37, 0.015, 0.016), (0.096, 0.392, 0.011, 0.011)):
                    tip = skin.ring([along(k, dd - half, -thin, x + half * 0.5), along(k, dd - half, thin, x + half * 0.5),
                                     along(k, dd + half, thin, x - half * 0.5), along(k, dd + half, -thin, x - half * 0.5)], h)
                    skin.bridge(edge, tip, "thumb")
                    edge = tip
                skin.cap(edge, "thumb")
            last = ring
        skin.cap(last, "hand")

        hip = rings[0]
        last = [crotch, hip[0], hip[f], hip[o], hip[b], hip[4]]
        for z, x, rx, ry, w, part in LEG:
            ring = skin.ring([(x + math.cos(math.radians(a)) * rx, k * (leg_y(z) + math.sin(math.radians(a)) * ry), z)
                              for a in (-90, -30, 30, 90, 150, 210)], bone(w))
            skin.bridge(last, ring, part)
            last = ring
        skin.cap(last, "sole")
    return skin.done()


def body_png():
    """The ramp above, and below it the flat of the hand, with the gaps
    between four fingers."""
    im = ramp(32, 32)
    d = ImageDraw.Draw(im)
    d.rectangle((0, 16, 31, 31), fill=(246, 244, 248, 255))
    for x in (8, 15, 22):
        d.rectangle((x, 23, x + 1, 31), fill=(206, 186, 184, 255))
    return png_bytes(im)


def hand_uv(p):
    """Across the hand, and along it."""
    a = math.radians(ARM_REST)
    d = (abs(p[1]) - SHOULDER[1]) * math.cos(a) - (p[2] - SHOULDER[2]) * math.sin(a)
    t = (d - WRIST) / (HAND[-1][0] - WRIST)
    return (0.5 + p[0] / 0.12, 0.5 + 0.5 * min(max(t, 0.02), 0.98))


def skirt():
    def at(z, rx, ry, give):
        """A ring that the legs pull at, each its own side of it."""
        ring = []
        for i in range(8):
            a = i * math.tau / 8  # the torso's own sides, so a hem lies over it
            s = math.sin(a)
            left = min(max(0.5 + s, 0), 1)
            ring.append(((math.cos(a) * rx, s * ry, z),
                         {"root": 1 - give, "calf.l": give * left, "calf.r": give * (1 - left)}, CLEAR))
        return ring
    return loft([at(0.52, 0.082, 0.136, 0.0), at(0.45, 0.09, 0.146, 0.05), at(0.37, 0.12, 0.178, 0.35), at(0.26, 0.15, 0.205, 0.55)])


def clothes(skin):
    trunk = {"hips", "waist", "chest", "shoulders", "cap", "sleeve"}
    sleeves = {"upper", "elbow", "fore"}
    legs = {"seat", "thigh", "knee", "shin"}
    out = {
        "tee": skin.mesh(trunk, 0.006),
        "sweater": skin.mesh(trunk | sleeves | {"collar"}, 0.009),
        "jacket": skin.mesh(trunk | sleeves, 0.011),
        "pants": skin.mesh({"hips", "ankle"} | legs, 0.004),
        "shorts": skin.mesh({"hips", "seat", "thigh"}, 0.005),
        "skirt": Mesh().add(skirt()),
        "shoes": skin.mesh({"foot", "sole"}, 0.004),
        "boots": skin.mesh({"foot", "sole", "ankle", "shin"}, 0.007),
    }
    # the jacket's collar stands up, and there's a seam down the front
    jacket = out["jacket"]
    jacket.add(Limb(X, Y, 8, [((0, 0, 0.84), 0.07, 0.085, mix(chest=1)), ((0, 0, 0.892), 0.062, 0.066, mix(neck=1))], half=0.0).tris())
    for z0, z1, x0, x1, bone in ((0.47, 0.6, 0.098, 0.095, "tummy"), (0.6, 0.72, 0.095, 0.096, "chest"), (0.72, 0.82, 0.096, 0.08, "chest")):
        jacket.add(Limb(X, Y, 4, [((x0, 0, z0), 0.008, 0.008, {bone: 1}), ((x1, 0, z1), 0.008, 0.008, {bone: 1})]).tris(), smooth=False)
    return out


# -- the head and what's on it, about the head bone

HEAD = (0.0, 0.0, 0.25)
HEAD_R = (0.27, 0.3, 0.265)
SEGS, RINGS = 16, 10
FRINGE = 0.4  # in front, hair stops here: above the brows
BRIM = 0.4  # and under a hat, everywhere


def globe(centre, r, segs=SEGS, rings=RINGS, uv=None, keep=None):
    """Triangles of an ellipsoid, a corner of the grid dead ahead (+x).
    `uv(az, el)` from the angles (radians); `keep(az, el)` for a face's middle."""
    def at(i, j):
        el = math.pi / 2 - math.pi * j / rings
        az = math.tau * i / segs - math.pi
        d = (math.cos(el) * math.cos(az), math.cos(el) * math.sin(az), math.sin(el))
        return tuple(centre[c] + d[c] * r[c] for c in range(3)), None, uv(az, el) if uv else CLEAR
    tris = []
    for j in range(rings):
        for i in range(segs):
            mid = (math.tau * (i + 0.5) / segs - math.pi, math.pi / 2 - math.pi * (j + 0.5) / rings)
            if keep and not keep(*mid):
                continue
            a, b, c, d = at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)
            tris += [(a, d, c), (a, c, b)]
    return tris


def head():
    m = Mesh().add(globe(HEAD, HEAD_R))
    for k in (1, -1):
        m.add(globe((0.0, 0.3 * k, 0.232), (0.045, 0.07, 0.08), 8, 6))
    return m


# How much of the head's front a face's picture wraps, each way from the
# middle: whole cells of the head's own grid, so it lies on the head.
FACE_AZ = math.tau * 3 / SEGS
FACE_EL = math.pi * 3 / RINGS


def face():
    # clear of the head by enough that depth tells them apart from afar
    grown = tuple(r + 0.012 for r in HEAD_R)
    return Mesh().add(globe(
        HEAD, grown,
        uv=lambda az, el: (0.5 + az / FACE_AZ / 2, 0.5 - el / FACE_EL / 2),
        keep=lambda az, el: abs(az) < FACE_AZ and abs(el) < FACE_EL), closed=False)


def shell(grow, keep):
    """The head's own skin, grown: where `keep(centre)`."""
    return dict(tris=globe(HEAD, tuple(r + grow for r in HEAD_R), SEGS, 12), keep=keep)


def scalp(down, fringe=FRINGE, front=0.09, top=9.0):
    """Hair down to `down` behind and at the sides, and to the fringe in front."""
    return lambda c: (c[2] > fringe if c[0] > front else c[2] > down) and c[2] < top


def spike(base, tip, r, n=5):
    """A lock of hair from `base` out to a point."""
    along = unit(sub(tip, base))
    u = unit(cross(along, (0.3, 1, 0.1)))
    v = cross(along, u)
    ring = lambda c, k: [(tuple(c[i] + (u[i] * math.cos(t) + v[i] * math.sin(t)) * k for i in range(3)), None, CLEAR)
                         for t in (i * math.tau / n for i in range(n))]
    mid = tuple(b + (t - b) * 0.5 for b, t in zip(base, tip))
    return loft([ring(base, r), ring(mid, r * 0.7), ring(tip, r * 0.05)])


def on_head(az, el, out=0.0):
    a, e = math.radians(az), math.radians(el)
    d = (math.cos(e) * math.cos(a), math.cos(e) * math.sin(a), math.sin(e))
    return tuple(HEAD[i] + d[i] * (HEAD_R[i] + out) for i in range(3))


def mane():
    """Long hair down the back."""
    st = [((-0.16, 0, 0.34), 0.13, 0.27), ((-0.19, 0, 0.1), 0.12, 0.27), ((-0.19, 0, -0.1), 0.08, 0.22), ((-0.18, 0, -0.3), 0.03, 0.13)]
    return Limb(X, Y, 10, [(c, a, b, None) for c, a, b in st]).tris()


def hair(under):
    """Every hair, or what's left of it under a hat."""
    top = BRIM + 0.05 if under else 9.0
    fringe = 9.0 if under else FRINGE
    out = {}

    def cut(grow, down, front=0.09):
        m = Mesh()
        return m.add(**shell(grow, scalp(down, fringe, front, top)))

    out["short"] = cut(0.022, 0.27)
    out["tuft"] = cut(0.022, 0.27)
    out["spikes"] = cut(0.022, 0.27)
    out["bob"] = cut(0.05, 0.03, 0.12)
    out["long"] = cut(0.035, 0.05)
    out["long"].add(mane(), keep=lambda c: c[2] < top)
    if not under:
        for az, tip in ((20, 0.13), (-25, 0.1), (0, 0.17)):
            out["tuft"].add(spike(on_head(az, 74), (0.16 - 0.1 * abs(az) / 25, az / 250, 0.5 + tip), 0.05))
        for el, n, turned in ((88, 1, 0), (58, 6, 30), (30, 8, 0)):
            for i in range(n):
                az = turned + i * 360 / n
                if el == 30 and abs((az + 180) % 360 - 180) < 50:
                    continue  # not over the face
                out["spikes"].add(spike(on_head(az, el), on_head(az, el + 4, 0.17), 0.075))
    return out


def disc(z, rx, ry, thick, x=0.0, n=16):
    """A round of something flat: a brim."""
    return Limb(X, Y, n, [((x, 0, z), rx, ry, None), ((x, 0, z + thick), rx, ry, None)], half=0.0).tris()


def dome(grow, base, tall=1.0):
    """The head's top from `base` up, grown: a level rim, closed beneath."""
    top = HEAD_R[2] + grow
    st = []
    for i in range(6):
        a = math.asin((base - HEAD[2]) / top)
        el = a + (math.pi / 2 - 0.02 - a) * i / 5
        z = HEAD[2] + top * math.sin(el)
        st.append(((0, 0, base + (z - base) * tall), (HEAD_R[0] + grow) * math.cos(el), (HEAD_R[1] + grow) * math.cos(el), None))
    return Limb(X, Y, SEGS, st, half=0.0).tris()


def hats():
    out = {}
    cap = Mesh().add(dome(0.035, BRIM))
    # the peak: the front half of a round, drooping as it goes
    peak = Limb(X, Y, 16, [((0.17, 0, BRIM - 0.02), 0.27, 0.2, None), ((0.16, 0, BRIM + 0.015), 0.26, 0.2, None)], half=0.0).tris()
    droop = lambda v: ((v[0][0], v[0][1], v[0][2] - max(0, v[0][0] - 0.2) * 0.25), v[1], v[2])
    cap.add([tuple(droop(v) for v in t) for t in peak])
    cap.add(globe((0, 0, 0.555), (0.025, 0.025, 0.015), 6, 4))
    out["cap"] = cap
    beanie = Mesh().add(dome(0.045, BRIM, 1.08))
    band = [(r, z) for r, z in ((0.03, BRIM - 0.035), (0.062, BRIM - 0.025), (0.066, BRIM + 0.03), (0.04, BRIM + 0.045))]
    sz = lambda z: math.sqrt(max(0.0, 1 - ((z - HEAD[2]) / HEAD_R[2]) ** 2))
    beanie.add(Limb(X, Y, 16, [((0, 0, z), HEAD_R[0] * sz(z) + r, HEAD_R[1] * sz(z) + r, None) for r, z in band], half=0.0).tris())
    beanie.add(globe((0, 0, 0.585), (0.06, 0.06, 0.055), 8, 6))
    out["beanie"] = beanie
    top = Mesh().add(disc(0.41, 0.37, 0.39, 0.022), smooth=False)
    top.add(Limb(X, Y, 16, [((0, 0, z), r * 0.95, r, None) for r, z in ((0.25, 0.415), (0.23, 0.53), (0.25, 0.68))], half=0.0).tris(), smooth=False)
    top.add(disc(0.432, 0.248, 0.26, 0.045), smooth=False)
    out["tophat"] = top
    return out


def build(assets, scripts):
    rig = Rig()
    white = png_bytes(ramp())
    skin = body_skin()
    skin.mesh(uv=hand_uv).skinned(assets / "body.glb", rig, body_png())
    for name, m in clothes(skin).items():
        m.skinned(assets / f"cl_{name}.glb", rig, white)
    head().static(assets / "head.glb", white)
    for name, m in hair(False).items():
        m.static(assets / f"hair_{name}.glb", white)
    for name, m in hair(True).items():
        m.static(assets / f"hair_{name}_under.glb", white)
    for name, m in hats().items():
        m.static(assets / f"hat_{name}.glb", white)
    faces = sorted(p.stem for p in (Path(__file__).resolve().parent.parent / "faces").glob("*.png"))
    for name in faces:
        im = Image.open(Path(__file__).resolve().parent.parent / "faces" / f"{name}.png").convert("RGBA")
        face().static(assets / f"face_{name}.glb", png_bytes(im))

    # how far each hat stands over the bare head, for the name tag
    tall = {n: max(v[0][2] for t, _ in m.tris for v in t) - HEAD[2] - HEAD_R[2] for n, m in hats().items()}

    lua = ["-- character_rig — generated by tools/gen_character.py; don't edit.",
           "-- Where things are on the player rig, for character.lua.", "",
           "RIG = {}", "-- how many times its size it's all made", f"RIG.unit = {UNIT}", "-- the faces there are (client/faces)", "RIG.faces = {"]
    lua += [f'\t"{name}",' for name in faces]
    lua += ["}", "-- how far each hat stands over the head", "RIG.hats = {"]
    lua += [f"\t{name} = {h:.3f}," for name, h in tall.items()]
    lua += ["}", "-- bones stretched with height, and their rest translations", "RIG.stretch = {"]
    for name in STRETCH:
        t = [c + 0.0 if abs(c) > 1e-9 else 0.0 for c in rig.moves[name]]
        lua.append(f'\t["{name}"] = {{ {t[0]:.4f}, {t[1]:.4f}, {t[2]:.4f} }},')
    lua += ["}", "-- how far the feet drop per unit of stretch, so the body is lifted that much",
            f"RIG.leg_drop = {HIP - ANKLE:.4f}", ""]
    (scripts / "character_rig.lua").write_text("\n".join(lua))
