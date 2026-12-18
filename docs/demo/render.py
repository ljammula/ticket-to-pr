#!/usr/bin/env python3
"""The README's demo.gif: a real run on a sample Go repo (T-910), replayed 20x faster.

plan.log and build.log are the captured runs (seconds, tab, line), trimmed: run paths dropped,
the plan summary cut to four of its lines, the next steps in the runner's current wording.
Regenerate: python3 docs/demo/render.py   (needs Pillow; TP_DEMO_FONT names a monospace .ttf)
"""
import os
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
W, H, PAD, SIZE, LINE = 1200, 440, 28, 16, 23
SPEED = 20  # the logs' seconds per demo second
BG, FG, DIM, BOX = "#282a36", "#f8f8f2", "#6272a4", "#44475a"
GREEN, YELLOW, PURPLE, CYAN = "#50fa7b", "#f1fa8c", "#bd93f9", "#8be9fd"
STAGES = ["ticket", "plan", "you review", "build", "gate", "PR"]
FONTS = [os.environ.get("TP_DEMO_FONT", ""), "/System/Library/Fonts/Menlo.ttc",
         "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"]
FONT = ImageFont.truetype(next(f for f in FONTS if f and os.path.exists(f)), SIZE)
SMALL = ImageFont.truetype(FONT.path, SIZE - 2)
CW = FONT.getlength("x")
COLS = int((W - 2 * PAD) / CW)
TOP = 96  # the terminal starts under the stage strip
PAST = "\x01"


def read_log(name):
    """[(seconds, line)] from a captured run."""
    rows = []
    for raw in (HERE / name).read_text().splitlines():
        t, _, text = raw.partition("\t")
        rows.append((int(t), text))
    return rows


def wrap(text):
    """Soft-wrap a line at word breaks; continuation lines are indented two columns."""
    indent = text[:len(text) - len(text.lstrip(" "))]
    out, line = [], indent
    for word in text.lstrip(" ").split(" "):
        if line and len(line) + 1 + len(word) > COLS:
            out.append(line)
            line = "  " + word
        else:
            line = f"{line} {word}" if line.strip() else line + word
    return out + [line]


def colour(line):
    """Spans of (text, colour) for one terminal line; a line from an earlier step starts with PAST."""
    if line.startswith(PAST):
        return [(line[1:], DIM)]
    head = {"$ ": GREEN, "PLAN READY": YELLOW, "DONE": GREEN, "== ": DIM, "Q1": CYAN, "Q3": CYAN,
            "Next:": PURPLE, "  ticket-to-pr --approve": PURPLE}
    for key, c in head.items():
        if line.startswith(key):
            if key in ("== ", "  ticket-to-pr --approve"):
                return [(line, c)]
            cut = len(key) if key != "PLAN READY" else line.index(":") + 1
            if key == "DONE":
                cut = line.index(" in ")
            return [(line[:cut], c)] + code_spans(line[cut:])
    return code_spans(line)


def code_spans(text):
    """`code` in cyan, the rest in the foreground colour."""
    return [(p, CYAN if i % 2 else FG) for i, p in enumerate(re.split(r"`([^`]*)`", text)) if p]


def draw_stages(d, state, clock):
    """The strip of stages: done (green check), active (purple), yours (yellow), skipped, to come."""
    x = PAD
    for i, name in enumerate(STAGES):
        s = state.get(name, "todo")
        label = {"done": "✓ " + name, "skip": name + ": --no-pr"}.get(s, name)
        if s == "active" and clock:
            label = f"{name} {clock}"
        w = int(SMALL.getlength(label)) + 28
        fill, text, line = {"done": (BOX, GREEN, GREEN), "active": (PURPLE, BG, PURPLE),
                            "you": (YELLOW, BG, YELLOW), "skip": (BG, DIM, DIM)}.get(s, (BG, DIM, BOX))
        d.rounded_rectangle([x, 30, x + w, 64], radius=17, fill=fill, outline=line, width=2)
        d.text((x + 14, 38), label, font=SMALL, fill=text)
        x += w
        if i < len(STAGES) - 1:
            d.text((x + 6, 38), "→", font=SMALL, fill=DIM)
            x += 30


def frame(lines, state, clock="", cursor=False):
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    draw_stages(d, state, clock)
    rows = [r for line in lines for r in wrap(line)]
    y = TOP
    for row in rows:
        x = PAD
        for text, c in colour(row):
            d.text((x, y), text, font=FONT, fill=c)
            x += FONT.getlength(text)
        y += LINE
    if cursor:
        d.rectangle([x + 2, y - LINE + 3, x + CW, y - 3], fill=FG)
    return img


class Reel:
    """Frames and how long each shows."""

    def __init__(self):
        self.frames = []

    def add(self, img, ms):
        self.frames.append((img, int(ms)))

    def typing(self, before, cmd, state):
        for n in range(0, len(cmd) + 1, 2):
            self.add(frame(before + ["$ " + cmd[:n]], state, cursor=True), 70)
        self.add(frame(before + ["$ " + cmd], state, cursor=True), 450)

    def run(self, before, log, state):
        """Replay a log: the active stage's clock counts the run's real seconds."""
        shown, start = list(before), log[0][0]
        for t, text in log:
            while start < t:
                self.add(frame(shown, state, f"0:{start:02d}"), 4 * 1000 / SPEED)
                start += 4
            shown.append(text)
        return shown

    def save(self, path):
        imgs = [f.quantize(colors=48, method=Image.Quantize.MEDIANCUT) for f, _ in self.frames]
        imgs[0].save(path, save_all=True, append_images=imgs[1:], loop=0, optimize=True,
                     duration=[ms for _, ms in self.frames], disposal=1)


def main():
    reel = Reel()
    state = {"ticket": "done", "plan": "active"}
    reel.typing([], "ticket-to-pr T-910", {"ticket": "done"})
    shown = reel.run(["$ ticket-to-pr T-910"], read_log("plan.log"), state)
    state = {"ticket": "done", "plan": "done", "you review": "you"}
    reel.add(frame(shown, state), 6500)
    state = {"ticket": "done", "plan": "done", "you review": "done", "build": "active"}
    past = [PAST + shown[0], PAST + shown[2], ""]  # the plan step, kept above the build
    reel.typing(past, "ticket-to-pr --approve T-910", {"ticket": "done", "plan": "done", "you review": "done"})
    shown = reel.run(past + ["$ ticket-to-pr --approve T-910"], read_log("build.log"), state)
    state = {s: "done" for s in STAGES[:5]} | {"PR": "skip"}
    reel.add(frame(shown, state), 5000)
    reel.save(HERE / "demo.gif")


if __name__ == "__main__":
    main()
