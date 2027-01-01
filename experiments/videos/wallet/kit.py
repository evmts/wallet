"""Drawing kit: 1280x720 Pillow frames, fades, captions and an ffmpeg pipe. No audio."""
import functools, pathlib, subprocess
from PIL import Image, ImageDraw, ImageFont

W, H, FPS = 1280, 720, 24
LEFT, RIGHT, CAPTION_TOP = 72, 1208, 628
PAPER, INK, PINE, LIME = (242, 244, 239), (18, 38, 33), (17, 46, 40), (209, 251, 139)
MUTED, LINE, WHITE, AMBER, LEAF = (84, 102, 95), (201, 210, 203), (255, 255, 255), (166, 84, 20), (38, 112, 84)
MIST = (196, 216, 207)
FONT_DIR = pathlib.Path("/usr/share/fonts/truetype/dejavu")
FACES = {"sans": "DejaVuSans.ttf", "bold": "DejaVuSans-Bold.ttf", "mono": "DejaVuSansMono.ttf", "monobold": "DejaVuSansMono-Bold.ttf"}


@functools.lru_cache(None)
def font(face, size):
    return ImageFont.truetype(str(FONT_DIR / FACES[face]), size)


def mix(a, b, k):
    return tuple(round(x + (y - x) * k) for x, y in zip(a, b))


def ease(t, start, length=0.45):
    k = min(1, max(0, (t - start) / length))
    return 1 - (1 - k) ** 3


class Canvas:
    """All helpers take `at`, the second at which the element fades in; text without one is there from the first frame. `issues` collects overflow."""
    def __init__(self, t=1e9, issues=None):
        self.im = Image.new("RGB", (W, H), PAPER)
        self.d, self.t, self.issues = ImageDraw.Draw(self.im), t, issues

    def text(self, x, y, s, size=24, face="sans", color=INK, bg=PAPER, at=-1, right=RIGHT, anchor="la"):
        k = ease(self.t, at)
        f = font(face, size)
        box = self.d.textbbox((x, y), s, font=f, anchor=anchor)
        if self.issues is not None and (box[0] < 24 or box[2] > right or box[3] > CAPTION_TOP - 4):
            self.issues.append(f"overflow {box} limit {right}: {s!r}")
        if k > 0:
            self.d.text((x, y), s, font=f, fill=mix(bg, color, k), anchor=anchor)
        return box[2]

    def box(self, x0, y0, x1, y1, fill=WHITE, at=0, outline=None, radius=10, bg=PAPER):
        k = ease(self.t, at)
        if k > 0:
            self.d.rounded_rectangle((x0, y0, x1, y1), radius, fill=mix(bg, fill, k), outline=mix(bg, outline, k) if outline else None, width=2)

    def line(self, x0, y0, x1, y1, color=INK, width=3, at=0, grow=0.6, arrow=False):
        k = ease(self.t, at, grow)
        if k <= 0:
            return
        x, y = x0 + (x1 - x0) * k, y0 + (y1 - y0) * k
        self.d.line((x0, y0, x, y), fill=color, width=width)
        if arrow and k > 0.98:
            if y0 == y1:
                s = 9 if x1 > x0 else -9
                self.d.polygon([(x1, y1), (x1 - s, y1 - 7), (x1 - s, y1 + 7)], fill=color)
            else:
                self.d.polygon([(x1, y1), (x1 - 7, y1 - 9), (x1 + 7, y1 - 9)], fill=color)

    def bar(self, x0, y0, x1, y1, color, at=0, grow=0.7):
        k = ease(self.t, at, grow)
        if k > 0:
            self.d.rectangle((x0, y0, x0 + (x1 - x0) * k, y1), fill=color)

    def dot(self, x, y, r, color, at=0):
        k = ease(self.t, at)
        if k > 0:
            self.d.ellipse((x - r * k, y - r * k, x + r * k, y + r * k), fill=color)

    def title(self, s):
        self.text(LEFT, 46, s, 36, "bold")

    def source(self, s):
        self.text(LEFT, 594, s, 17, color=MUTED)

    def code(self, x, y, w, lines, cite, at=0, size=20, gap=31, hot=()):
        h = gap * len(lines) + 62
        self.box(x, y, x + w, y + h, PINE, at)
        for i, s in enumerate(lines):
            self.text(x + 22, y + 18 + i * gap, s, size, "mono", LIME if i in hot else WHITE, PINE, at + 0.12 * i, x + w - 14)
        self.text(x + 22, y + h - 33, cite, 17, "sans", MIST, PINE, at, x + w - 14)
        return y + h


def wrap(s, f, width):
    out, cur = [], ""
    for word in s.split():
        trial = (cur + " " + word).strip()
        if f.getlength(trial) > width:
            out.append(cur)
            cur = word
        else:
            cur = trial
    return out + [cur]


class Video:
    """scenes: [(seconds, draw(canvas), [caption, ...])]. Captions split a scene by reading length."""
    def __init__(self, name, scenes):
        self.name, self.scenes, self.cues, t = name, scenes, [], 0
        for seconds, _, caps in scenes:
            total, start = sum(len(c) for c in caps), t
            for c in caps:
                end = start + seconds * len(c) / total
                self.cues.append((round(start * FPS) / FPS, round(end * FPS) / FPS, c))
                start = end
            t += seconds
        self.seconds = t

    def scene_at(self, t):
        for seconds, draw, _ in self.scenes:
            if t < seconds:
                return draw, t
            t -= seconds
        return draw, seconds

    def frame(self, t, issues=None):
        draw, local = self.scene_at(t)
        c = Canvas(local, issues)
        draw(c)
        c.d.rectangle((0, CAPTION_TOP, W, H), fill=PINE)
        cap = next((s for a, b, s in self.cues if a <= t < b), self.cues[-1][2])
        f = font("sans", 25)
        lines = wrap(cap, f, 1120)
        for i, s in enumerate(lines):
            c.d.text((W / 2, CAPTION_TOP + 46 + (i - (len(lines) - 1) / 2) * 34), s, font=f, fill=WHITE, anchor="mm")
        c.d.rectangle((0, H - 4, W * t / self.seconds, H), fill=LIME)
        return c.im

    def vtt(self):
        def ts(x):
            ms = round(x * 1000)
            return f"{ms // 3600000:02}:{ms // 60000 % 60:02}:{ms // 1000 % 60:02}.{ms % 1000:03}"
        return "WEBVTT\n\n" + "\n".join(f"{i}\n{ts(a)} --> {ts(b)}\n{s}\n" for i, (a, b, s) in enumerate(self.cues, 1))

    def render(self, out):
        cmd = ["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{W}x{H}", "-r", str(FPS), "-i", "-",
               "-an", "-c:v", "libx264", "-preset", "medium", "-crf", "18", "-pix_fmt", "yuv420p", "-threads", "1",
               "-x264-params", "threads=1", "-movflags", "+faststart", str(out)]
        p = subprocess.Popen(cmd, stdin=subprocess.PIPE)
        for i in range(round(self.seconds * FPS)):
            p.stdin.write(self.frame(i / FPS).tobytes())
        p.stdin.close()
        if p.wait():
            raise SystemExit("ffmpeg failed")
