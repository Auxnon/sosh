"""Draws the faces players start with into ../faces/*.png, traced from the
owner's sketch. Run by hand, only to start one over: the PNGs are the source
gen_character.py reads, so they can just as well be edited in any paint program.

A face is 128x96 on clear. It wraps the front of the head: the middle of the
picture is the middle of the face, and its left is the viewer's left.
"""

from pathlib import Path

from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent.parent / "faces"
W, H, BIG = 128, 96, 8
EYE_Y = 47  # where the line of the eyes falls
INK = (34, 26, 32, 255)
WHITE = (250, 248, 242, 255)
RED = (150, 44, 54, 255)


class Face:
    """Draws in the sketch's own pixels: `mid` is between its eyes, `k` how
    many of ours one of its pixels is."""

    def __init__(self, mid, k):
        self.im = Image.new("RGBA", (W * BIG, H * BIG), (0, 0, 0, 0))
        self.d = ImageDraw.Draw(self.im)
        self.mid, self.k = mid, k

    def at(self, x, y):
        return ((W / 2 + (x - self.mid[0]) * self.k) * BIG, (EYE_Y + (y - self.mid[1]) * self.k) * BIG)

    def curve(self, pts, steps=12):
        """Through all of `pts`, smoothly (Catmull-Rom)."""
        p = [pts[0]] + list(pts) + [pts[-1]]
        out = []
        for i in range(1, len(p) - 2):
            for s in range(steps + 1):
                t = s / steps
                out.append(tuple(
                    0.5 * (2 * p[i][c] + (p[i + 1][c] - p[i - 1][c]) * t
                           + (2 * p[i - 1][c] - 5 * p[i][c] + 4 * p[i + 1][c] - p[i + 2][c]) * t * t
                           + (3 * p[i][c] - p[i - 1][c] - 3 * p[i + 1][c] + p[i + 2][c]) * t ** 3)
                    for c in (0, 1)))
        return out

    def line(self, *pts, w=3.2, smooth=True, ink=INK):
        q = [self.at(*p) for p in (self.curve(pts) if smooth and len(pts) > 2 else pts)]
        r = w * BIG / 2
        self.d.line(q, fill=ink, width=round(2 * r), joint="curve")
        for x, y in (q[0], q[-1]):
            self.d.ellipse((x - r, y - r, x + r, y + r), fill=ink)

    def shape(self, pts, fill, w=3.2, smooth=True):
        loop = list(pts) + [pts[0]]
        q = self.curve(loop) if smooth else loop
        self.d.polygon([self.at(*p) for p in q], fill=fill)
        if w:
            self.line(*q, w=w, smooth=False)

    def oval(self, x, y, rx, ry, fill, w=3.2):
        x0, y0 = self.at(x - rx, y - ry)
        x1, y1 = self.at(x + rx, y + ry)
        o = w * BIG / 2
        if w:
            self.d.ellipse((x0 - o, y0 - o, x1 + o, y1 + o), fill=INK)
            x0, y0, x1, y1 = x0 + o, y0 + o, x1 - o, y1 - o
        self.d.ellipse((x0, y0, x1, y1), fill=fill)

    def save(self, name):
        im = self.im.resize((W, H), Image.LANCZOS)
        # crisp edges: a texel is there or it isn't
        im.putalpha(im.getchannel("A").point(lambda a: 255 if a >= 128 else 0))
        im.save(OUT / f"{name}.png")


def smirk():
    f = Face((252, 172), 0.386)
    f.oval(180, 172, 27, 28, WHITE)
    f.oval(325, 172, 26, 30, WHITE)
    f.oval(175, 176, 9, 10, INK, w=0)
    f.oval(319, 175, 9, 10, INK, w=0)
    f.line((200, 228), (222, 240), (250, 244), (278, 238))
    f.save("smirk")


def angry():
    f = Face((713, 155), 0.35)
    f.oval(633, 157, 48, 39, WHITE)
    f.oval(795, 152, 39, 34, WHITE)
    f.oval(642, 157, 21, 14, INK, w=0)
    f.oval(787, 152, 14, 16, INK, w=0)
    f.line((598, 84), (655, 112), (714, 146), w=4.5)
    f.line((742, 138), (778, 118), (818, 104), w=4.5)
    f.shape([(678, 236), (702, 198), (732, 176), (758, 192), (770, 228)], WHITE, smooth=False)
    f.line((708, 200), (712, 232), w=2.4)
    f.line((734, 184), (740, 230), w=2.4)
    f.line((666, 236), (776, 226))
    f.save("angry")


def sad():
    f = Face((1170, 176), 0.37)
    f.line((1079, 140), (1098, 113), (1124, 108), (1160, 120))
    f.line((1202, 128), (1236, 118), (1268, 124))
    f.line((1036, 184), (1090, 178), (1148, 160))
    f.line((1068, 198), (1108, 182), (1150, 168))
    f.line((1206, 162), (1250, 168), (1278, 192))
    f.line((1206, 162), (1222, 176), (1246, 192))
    f.shape([(1124, 274), (1134, 234), (1160, 212), (1204, 216), (1230, 246), (1236, 268), (1222, 268),
             (1196, 250), (1160, 250), (1138, 266)], RED)
    f.save("sad")


def happy():
    f = Face((738, 592), 0.42)
    f.line((616, 554), (640, 563), (664, 562))
    f.line((614, 585), (640, 582), smooth=False)
    f.line((628, 618), (644, 600), smooth=False)
    f.line((854, 601), (832, 597), smooth=False)
    f.line((842, 628), (822, 616), smooth=False)
    f.line((813, 650), (804, 630), smooth=False)
    f.oval(682, 590, 41, 33, WHITE)
    f.oval(795, 595, 38, 38, WHITE)
    for x, y in ((684, 590), (794, 595)):
        f.oval(x, y, 23, 23, INK, w=0)
        f.oval(x, y, 11, 11, WHITE, w=0)
    f.shape([(702, 628), (736, 640), (772, 644), (764, 672), (744, 685), (718, 668)], RED)
    f.save("happy")


def deadpan():
    f = Face((1180, 598), 0.42)
    for x in (1121, 1239):
        f.shape([(x - 25, 580), (x + 25, 580), (x + 22, 608), (x, 622), (x - 22, 608)], WHITE, smooth=False)
        f.oval(x, 601, 7, 7, INK, w=0)
    f.line((1072, 578), (1164, 579), w=4)
    f.line((1214, 580), (1284, 574), w=4)
    f.line((1124, 638), (1239, 637))
    f.line((1160, 659), (1188, 659))
    f.save("deadpan")


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    for draw in (smirk, angry, sad, happy, deadpan):
        draw()
