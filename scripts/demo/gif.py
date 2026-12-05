#!/usr/bin/env python3
"""Render `make demo` as docs/demo.gif. Regenerate after changing the demo:

    make demo-gif

Runs the real demo and draws its real output, colours included, so the GIF
cannot drift from what `make demo` prints. Needs Pillow and a monospace font
(Menlo on macOS, DejaVu Sans Mono on Linux).

ponytail: a hand-rolled renderer for one GIF. Use vhs or asciinema if you need
cursor movement or a real terminal emulator.
"""
import os
import re
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = os.path.join(ROOT, "docs", "demo.gif")
FONTS = ["/System/Library/Fonts/Menlo.ttc", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"]
SIZE, COLS, PAD, BAR = 15, 96, 22, 34
BG, FG, DIM = (24, 26, 33), (220, 223, 228), (120, 126, 140)
COLOR = {"31": (240, 98, 98), "32": (110, 210, 130), "33": (240, 196, 90)}


def font(bold):
    for f in FONTS:
        if os.path.exists(f):
            # Menlo.ttc: index 1 is bold. DejaVu ships bold as a separate file.
            if f.endswith(".ttc"):
                return ImageFont.truetype(f, SIZE, index=1 if bold else 0)
            return ImageFont.truetype(f.replace(".ttf", "-Bold.ttf") if bold else f, SIZE)
    sys.exit("no monospace font found; add one to FONTS")


def styled(line):
    """'\x1b[1mtext\x1b[0m' -> [(char, colour, bold)]."""
    out, col, bold = [], FG, False
    for part in re.split(r"(\x1b\[[0-9;]*m)", line):
        m = re.fullmatch(r"\x1b\[([0-9;]*)m", part)
        if not m:
            out += [(ch, col, bold) for ch in part]
            continue
        for code in (m.group(1) or "0").split(";"):
            if code == "0":
                col, bold = FG, False
            elif code == "1":
                bold = True
            elif code in COLOR:
                col = COLOR[code]
    return out


def wrap(cells):
    """Greedy word wrap that keeps each character's style."""
    if len(cells) <= COLS:
        return [cells]
    text = "".join(c[0] for c in cells)
    lead = len(text) - len(text.lstrip())
    indent = [(" ", FG, False)] * (lead + 2)
    rows, row = [], cells[:lead]
    for m in re.finditer(r"\S+\s*", text):
        word = cells[m.start():m.end()]
        if len(row) > lead and len(row) + len(m.group().rstrip()) > COLS:
            rows.append(row)
            row = list(indent)
        row += word
    rows.append(row)
    return rows


def main():
    raw = subprocess.run(["make", "-s", "demo"], cwd=ROOT, capture_output=True, text=True).stdout
    lines = [r for line in raw.rstrip("\n").split("\n") for r in wrap(styled(line))]
    reg, bld = font(False), font(True)
    cw = reg.getbbox("M")[2]
    lh = int(SIZE * 1.55)
    W = PAD * 2 + cw * COLS
    H = BAR + PAD * 2 + lh * (len(lines) + 2)

    def frame(shown, typed, cursor=True):
        im = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(im)
        d.rectangle([0, 0, W, BAR], fill=(36, 39, 48))
        for i, c in enumerate([(237, 106, 94), (245, 191, 79), (98, 197, 84)]):
            d.ellipse([14 + i * 20, 11, 26 + i * 20, 23], fill=c)
        d.text((W // 2, BAR // 2), "make demo", font=reg, fill=DIM, anchor="mm")
        y = BAR + PAD
        d.text((PAD, y), "$ ", font=bld, fill=COLOR["32"])
        d.text((PAD + cw * 2, y), typed, font=reg, fill=FG)
        if cursor and shown is None:
            d.rectangle([PAD + cw * (2 + len(typed)), y + 2, PAD + cw * (3 + len(typed)), y + SIZE + 2], fill=FG)
        for row, line in enumerate(lines[:shown or 0]):
            x, yy = PAD, y + lh * (row + 1)
            for ch, col, b in line:
                # Bold Menlo has no box-drawing glyphs; draw those regular.
                d.text((x, yy), ch, font=bld if b and ch != "─" else reg, fill=col)
                x += cw
        return im

    frames, durs = [], []
    def add(im, ms):
        frames.append(im); durs.append(ms)

    add(frame(None, ""), 700)
    for i in range(1, len("make demo") + 1):
        add(frame(None, "make demo"[:i]), 70)
    add(frame(None, "make demo"), 500)
    for n in range(1, len(lines) + 1):
        plain = "".join(c[0] for c in lines[n - 1])
        # Pause long enough to read the line that matters: the arrows are the
        # verdicts, the bold rules are section headers.
        hold = 2600 if plain.startswith("→") else 900 if plain.startswith("──") else 450 if plain.strip() else 150
        add(frame(n, "make demo", False), hold)
    durs[-1] = 6000
    frames[0].save(OUT, save_all=True, append_images=frames[1:], duration=durs, loop=0, optimize=True)
    print(f"wrote {os.path.relpath(OUT, ROOT)}: {len(frames)} frames, {sum(durs) / 1000:.0f}s, "
          f"{os.path.getsize(OUT) // 1024} KB, {W}x{H}")


if __name__ == "__main__":
    main()
