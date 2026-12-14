"""Engrave transcribed notes as sheet music (treble, bass or grand staff).

Usage:
    python render_sheet_music.py results/<name>_notes.json [--out file.png] [--grid 0.25]
                                 [--clef auto|treble|bass|grand] [--show]

Input is the JSON written by matlab/transcribe_main.m. Notes are quantized with the
same code as render_piano_roll.py, then drawn with matplotlib only.

Each staff uses one rhythm, with ties preserving notes across changes in the chord.
The renderer uses sharps without a key signature and flags instead of beams.
"""
import argparse
import json
import math
import sys
from pathlib import Path

import matplotlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from render_piano_roll import as_list, midi_name, quantize  # noqa: E402

LETTER_STEP = (0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6)
IS_SHARP = (False, True, False, True, False, False, True, False, True, False, True, False)
CLEF_BOTTOM = {"treble": 30, "bass": 18}             # diatonic step of the bottom line (E4, G2)
CLEF_RANGE = {"treble": (53, 88), "bass": (33, 67)}  # MIDI range within 3 ledger lines
GRIDS = {1.0: "quarter", 0.5: "8th", 0.25: "16th", 0.125: "32nd"}
DURATIONS = (4, 3, 2, 1.5, 1, 0.75, 0.5, 0.375, 0.25, 0.125)  # beats, longest first
BASE_VALUES = (4.0, 2.0, 1.0, 0.5, 0.25, 0.125)
VALUE_CODES = {4.0: "w", 2.0: "h", 1.0: "q", 0.5: "8", 0.25: "16", 0.125: "32"}
FLAG_COUNT = {0.5: 1, 0.25: 2, 0.125: 3}

SPACE_IN = 0.1             # inches per staff space (all drawing is in staff spaces)
SPACE_PT = SPACE_IN * 72
LINE_LEN = 100.0           # target system length
HEAD_W, HEAD_H = 1.25, 0.86
GRAND_SPLIT = 60           # C4 and up -> treble


# ---------------------------------------------------------------- notes and rhythm
def load_notes(data):
    notes = []
    for raw in as_list(data.get("estNotes")):
        try:
            onset, offset = float(raw["onset"]), float(raw["offset"])
            midi = int(round(float(raw["midi"])))
        except (KeyError, TypeError, ValueError, OverflowError):
            continue
        if math.isfinite(onset) and math.isfinite(offset) and 0 <= midi <= 127:
            notes.append({"onset": onset, "offset": max(onset, offset), "midi": midi})
    return sorted(notes, key=lambda n: n["onset"])


def read_meter(data, grid):
    try:
        num, den = int(data["timeSig"][0]), int(data["timeSig"][1])
    except (KeyError, TypeError, ValueError, IndexError):
        num, den = 4, 4
    if num <= 0 or den <= 0 or den & (den - 1):
        num, den = 4, 4
    bar_ticks = num * 4 / den / grid
    if abs(bar_ticks - round(bar_ticks)) > 1e-9:
        raise SystemExit(f"--grid {grid:g} does not fit a {num}/{den} bar; use a smaller grid")
    return num, den, int(round(bar_ticks))


def to_ticks(notes, bpm, grid):
    """(start, end, midi) in grid ticks, anchored at the first note like the piano roll."""
    if not notes:
        return []
    ends = {}
    for note in quantize(notes, bpm, notes[0]["onset"], grid):
        start = int(round(note["start"] / grid))
        key = (start, note["midi"])
        ends[key] = max(ends.get(key, 0), start + max(1, int(round(note["dur"] / grid))))
    return sorted((start, end, midi) for (start, midi), end in ends.items())


def pick_staves(ticks, mode):
    if mode in ("treble", "bass"):
        return [mode]
    if mode == "grand":
        return ["treble", "bass"]
    if not ticks:
        return ["treble"]
    lo = min(t[2] for t in ticks)
    hi = max(t[2] for t in ticks)
    for clef in ("treble", "bass"):
        if CLEF_RANGE[clef][0] <= lo and hi <= CLEF_RANGE[clef][1]:
            return [clef]
    return ["treble", "bass"]


def to_chords(ticks):
    """Split at note starts and ends, tracking pitches held across each split."""
    starts = {}
    boundaries = set()
    for start, end, midi in ticks:
        starts.setdefault(start, {})[midi] = end
        boundaries.update((start, end))

    active = {}
    chords = []
    points = sorted(boundaries)
    for start, end in zip(points, points[1:]):
        attacks = starts.get(start, {})
        active = {midi: release for midi, release in active.items() if release > start}
        held = active.keys() - attacks.keys()
        active.update(attacks)
        if not active:
            continue
        if chords and chords[-1][1] == start and held == active.keys() == set(chords[-1][2]):
            # A same-pitch retrigger can supersede an end boundary.
            previous_start, _, pitches, incoming = chords[-1]
            chords[-1] = (previous_start, end, pitches, incoming)
        else:
            chords.append((start, end, sorted(active), held))
    return chords


def split_length(length, allowed):
    parts = []
    while length > 0:
        part = next(a for a in allowed if a <= length)
        parts.append(part)
        length -= part
    return parts


def split_rest(offset, length, allowed):
    """Rests start on a multiple of their own length so beats stay visible."""
    parts = []
    while length > 0:
        part = next(a for a in allowed if a <= length and offset % a == 0)
        parts.append(part)
        offset += part
        length -= part
    return parts


def note_value(beats):
    for base in BASE_VALUES:
        if abs(beats - base) < 1e-9:
            return base, False
        if abs(beats - 1.5 * base) < 1e-9:
            return base, True
    raise ValueError(f"unsupported duration {beats} beats")


def make_pieces(chords, staff, bar_ticks, n_bars, grid):
    """Notes and rests cut at bar lines and into writable values; tied pieces linked."""
    allowed = [int(round(d / grid)) for d in DURATIONS
               if d >= grid and abs(d / grid - round(d / grid)) < 1e-9]
    rest_allowed = [int(round(d / grid)) for d in BASE_VALUES if d >= grid]
    events, pos = [], 0
    for start, end, pitches, held in chords:
        if start > pos:
            events.append((pos, start, None, set()))
        events.append((start, end, pitches, held))
        pos = end
    if pos < n_bars * bar_ticks:
        events.append((pos, n_bars * bar_ticks, None, set()))

    pieces = []
    for start, end, pitches, held in events:
        pos = start
        while pos < end:
            bar = pos // bar_ticks
            seg_end = min(end, (bar + 1) * bar_ticks)
            full_bar = pos == bar * bar_ticks and seg_end == (bar + 1) * bar_ticks
            if pitches is None:
                lengths = [seg_end - pos] if full_bar else \
                    split_rest(pos - bar * bar_ticks, seg_end - pos, rest_allowed)
            else:
                lengths = split_length(seg_end - pos, allowed)
            for length in lengths:
                piece = {"staff": staff, "bar": bar, "start": pos, "len": length,
                         "pitches": pitches, "whole_bar": pitches is None and full_bar,
                         "tie_to": None, "tied_from": held, "accs": {}}
                if not piece["whole_bar"]:
                    piece["value"], piece["dotted"] = note_value(length * grid)
                if held:
                    pieces[-1]["tie_to"] = piece
                pieces.append(piece)
                if pitches:
                    held = set(pitches)
                pos += length
    return pieces


def staff_step(midi):
    return 7 * (midi // 12 - 1) + LETTER_STEP[midi % 12]


def mark_accidentals(pieces):
    """Sharps/naturals carry through the bar on each staff position; tied notes get none."""
    state, bar = {}, None
    for piece in pieces:
        if piece["bar"] != bar:
            state, bar = {}, piece["bar"]
        if not piece["pitches"]:
            continue
        for midi in piece["pitches"]:
            if midi in piece["tied_from"]:
                continue
            step = staff_step(midi)
            want = "sharp" if IS_SHARP[midi % 12] else "natural"
            if state.get(step, "natural") != want:
                piece["accs"][midi] = want
            state[step] = want


# ---------------------------------------------------------------- per-piece geometry
def layout_piece(piece, bottom):
    """Head offsets, stem, accidentals and extents, relative to (x, staff base)."""
    if not piece["pitches"]:
        piece["left"], piece["right"] = 0.8, 0.8 + (0.9 if piece.get("dotted") else 0)
        piece["top"], piece["bot"] = 4.0, -0.5
        return
    value = piece["value"]
    heads = sorted(({"midi": m, "step": staff_step(m)} for m in piece["pitches"]),
                   key=lambda h: (h["step"], h["midi"]))
    for head in heads:
        head["y"] = (head["step"] - bottom) / 2
        head["dx"] = 0.0
    y_lo, y_hi = heads[0]["y"], heads[-1]["y"]
    up = value == 4.0 or (y_lo + y_hi) / 2 < 2
    side = 1 if up else -1
    prev = None
    for head in (heads if up else heads[::-1]):
        if prev and abs(head["step"] - prev["step"]) <= 1 and prev["dx"] == 0:
            head["dx"] = side * HEAD_W * 0.94
        prev = head

    piece["heads"], piece["up"] = heads, up
    piece["flags"] = FLAG_COUNT.get(value, 0)
    right = max(h["dx"] for h in heads) + HEAD_W / 2
    left = -min(h["dx"] for h in heads) + HEAD_W / 2
    top, bot = y_hi + 0.5, y_lo - 0.5
    if value < 4.0:
        stem_len = 3.5 + 0.5 * max(0, piece["flags"] - 1)
        piece["stem_x"] = side * (HEAD_W / 2 - 0.06)
        if up:
            piece["stem"] = (y_lo + 0.15, max(y_hi + stem_len, 2.0))
            top = max(top, piece["stem"][1])
            if piece["flags"]:
                right = max(right, piece["stem_x"] + 1.4)
        else:
            piece["stem"] = (y_hi - 0.15, min(y_lo - stem_len, 2.0))
            bot = min(bot, piece["stem"][1])
            if piece["flags"]:
                right = max(right, piece["stem_x"] + 1.4)

    columns = []
    head_left = min(h["dx"] for h in heads) - HEAD_W / 2
    for head in heads[::-1]:
        head["acc"] = piece["accs"].get(head["midi"])
        if not head["acc"]:
            continue
        col = next((c for c, ys in enumerate(columns) if all(abs(head["y"] - y) >= 2.5 for y in ys)),
                   len(columns))
        if col == len(columns):
            columns.append([])
        columns[col].append(head["y"])
        head["acc_x"] = head_left - 0.85 - 1.15 * col
        left = max(left, -head["acc_x"] + 0.6)
        top, bot = max(top, head["y"] + 1.4), min(bot, head["y"] - 1.4)

    if piece["dotted"]:
        piece["dot_x"] = max(h["dx"] for h in heads) + HEAD_W / 2 + 0.45
        right = max(right, piece["dot_x"] + 0.35)
    piece["left"], piece["right"] = left, right
    piece["top"], piece["bot"] = max(top, 4.0), min(bot, 0.0)
    if piece["tie_to"] or piece["tied_from"]:
        piece["top"], piece["bot"] = max(piece["top"], y_hi + 1.4), min(piece["bot"], y_lo - 1.4)


def gap_width(beats):
    return 1.6 + 2.4 * math.sqrt(beats)


def layout_bar(bar_pieces, bar_start, bar_ticks, grid):
    """Natural x of each onset in the bar (shared by all staves) and the bar width."""
    points = sorted({p["start"] for p in bar_pieces if not p["whole_bar"]})
    if not points:
        return {}, 1.5 + gap_width(bar_ticks * grid)
    need_l = {t: max(p["left"] for p in bar_pieces if p["start"] == t and not p["whole_bar"])
              for t in points}
    need_r = {t: max(p["right"] for p in bar_pieces if p["start"] == t and not p["whole_bar"])
              for t in points}
    xs, x = {}, max(1.4, need_l[points[0]] + 0.6)
    for idx, t in enumerate(points):
        xs[t] = x
        nxt = points[idx + 1] if idx + 1 < len(points) else bar_start + bar_ticks
        nxt_left = need_l[nxt] if idx + 1 < len(points) else 0.6
        x += max(gap_width((nxt - t) * grid), need_r[t] + nxt_left + 0.35)
    return xs, x


# ---------------------------------------------------------------- drawing primitives
def lw(spaces):
    return spaces * SPACE_PT


def smooth(points, per_seg=10):
    """Catmull-Rom curve through the points."""
    padded = [points[0]] + list(points) + [points[-1]]
    out = []
    for i in range(1, len(padded) - 2):
        p0, p1, p2, p3 = padded[i - 1:i + 3]
        for k in range(per_seg):
            t = k / per_seg
            out.append(tuple(0.5 * (2 * p1[j] + (p2[j] - p0[j]) * t
                                    + (2 * p0[j] - 5 * p1[j] + 4 * p2[j] - p3[j]) * t * t
                                    + (3 * p1[j] - p0[j] - 3 * p2[j] + p3[j]) * t ** 3)
                             for j in (0, 1)))
    out.append(tuple(points[-1]))
    return out


def stroke(ax, ctrl, widths, x0, y0, per_seg=10):
    """Calligraphic stroke: smooth centerline with a width per control point."""
    from matplotlib.collections import PolyCollection
    path = smooth(ctrl, per_seg)
    wid = []
    for i in range(len(widths) - 1):
        wid += [widths[i] + (widths[i + 1] - widths[i]) * k / per_seg for k in range(per_seg)]
    wid.append(widths[-1])
    edges = []
    for i, (x, y) in enumerate(path):
        ax_, ay_ = path[max(i - 1, 0)]
        bx_, by_ = path[min(i + 1, len(path) - 1)]
        norm = math.hypot(bx_ - ax_, by_ - ay_) or 1.0
        nx, ny = -(by_ - ay_) / norm * wid[i] / 2, (bx_ - ax_) / norm * wid[i] / 2
        edges.append(((x0 + x + nx, y0 + y + ny), (x0 + x - nx, y0 + y - ny)))
    quads = [[a[0], b[0], b[1], a[1]] for a, b in zip(edges, edges[1:])]
    ax.add_collection(PolyCollection(quads, facecolors="black", edgecolors="black",
                                     linewidths=lw(0.02)))


def poly(ax, pts, x0=0.0, y0=0.0):
    from matplotlib.patches import Polygon
    ax.add_patch(Polygon([(x0 + x, y0 + y) for x, y in pts], closed=True, fc="black", ec="none"))


def line(ax, x1, y1, x2, y2, width, cap="butt"):
    ax.plot([x1, x2], [y1, y2], color="black", lw=lw(width), solid_capstyle=cap)


def draw_treble_clef(ax, x0, base):
    ctrl = [(1.42, 1.32), (1.05, 1.5), (0.85, 1.05), (1.15, 0.45), (1.8, 0.35), (2.3, 0.85),
            (2.3, 1.7), (1.75, 2.35), (1.0, 2.65), (0.55, 3.2), (0.65, 4.1), (1.25, 4.85),
            (1.75, 5.6), (1.75, 6.35), (1.4, 6.55), (1.1, 6.0), (1.12, 4.8), (1.35, 2.6),
            (1.55, 0.4), (1.6, -0.7), (1.3, -1.45), (0.8, -1.5)]
    widths = [0.12, 0.16, 0.24, 0.3, 0.3, 0.28, 0.24, 0.2, 0.16, 0.2, 0.26, 0.24,
              0.2, 0.14, 0.1, 0.12, 0.16, 0.18, 0.18, 0.18, 0.16, 0.14]
    stroke(ax, ctrl, widths, x0, base)
    from matplotlib.patches import Circle
    ax.add_patch(Circle((x0 + 0.8, base - 1.2), 0.38, fc="black", ec="none"))


def draw_bass_clef(ax, x0, base):
    from matplotlib.patches import Circle
    ax.add_patch(Circle((x0 + 0.75, base + 3.0), 0.36, fc="black", ec="none"))
    stroke(ax, [(0.55, 3.15), (1.0, 3.85), (1.8, 4.0), (2.4, 3.4), (2.35, 2.3),
                (1.6, 1.25), (0.45, 0.25)],
           [0.18, 0.22, 0.3, 0.42, 0.4, 0.26, 0.08], x0, base)
    for dot_y in (3.5, 2.5):
        ax.add_patch(Circle((x0 + 3.0, base + dot_y), 0.19, fc="black", ec="none"))


def draw_brace(ax, x, y_top, y_bot):
    mid, h = (y_top + y_bot) / 2, (y_top - y_bot) / 2
    for sgn in (1, -1):
        pts = [(0.0, 1.0), (-0.45, 0.82), (-0.4, 0.45), (-0.45, 0.12), (-0.85, 0.0)]
        stroke(ax, [(x + px, mid + sgn * py * h) for px, py in pts],
               [0.08, 0.3, 0.34, 0.3, 0.06], 0.0, 0.0)


def draw_sharp(ax, cx, cy):
    line(ax, cx - 0.22, cy - 1.15, cx - 0.22, cy + 1.3, 0.11)
    line(ax, cx + 0.22, cy - 1.3, cx + 0.22, cy + 1.15, 0.11)
    for yc in (cy + 0.42, cy - 0.42):
        poly(ax, [(cx - 0.55, yc - 0.28), (cx + 0.55, yc + 0.02),
                  (cx + 0.55, yc + 0.26), (cx - 0.55, yc - 0.04)])


def draw_natural(ax, cx, cy):
    line(ax, cx - 0.3, cy - 0.65, cx - 0.3, cy + 1.35, 0.11)
    line(ax, cx + 0.3, cy - 1.35, cx + 0.3, cy + 0.65, 0.11)
    for yc in (cy + 0.42, cy - 0.42):
        poly(ax, [(cx - 0.3, yc - 0.2), (cx + 0.3, yc + 0.0),
                  (cx + 0.3, yc + 0.24), (cx - 0.3, yc + 0.04)])


def draw_flag(ax, sx, tip, up, idx):
    from matplotlib.path import Path as MPath
    from matplotlib.patches import PathPatch
    sgn = -1 if up else 1
    ty = tip - sgn * 0.85 * idx
    pts = [(0, 0), (0.15, 1.0), (1.35, 1.25), (0.95, 2.9), (1.05, 1.75), (0.35, 1.45), (0, 1.05),
           (0, 0)]
    verts = [(sx + px, ty + sgn * py) for px, py in pts]
    codes = [MPath.MOVETO] + [MPath.CURVE4] * 6 + [MPath.CLOSEPOLY]
    ax.add_patch(PathPatch(MPath(verts, codes), fc="black", ec="none"))


def draw_tie(ax, x1, x2, y, sgn):
    from matplotlib.path import Path as MPath
    from matplotlib.patches import PathPatch
    if x2 - x1 < 0.3:
        return
    span = x2 - x1
    h = min(1.1, 0.35 + 0.06 * span)
    verts = [(x1, y), (x1 + 0.25 * span, y + sgn * h), (x1 + 0.75 * span, y + sgn * h), (x2, y),
             (x1 + 0.75 * span, y + sgn * (h - 0.17)), (x1 + 0.25 * span, y + sgn * (h - 0.17)),
             (x1, y), (x1, y)]
    codes = [MPath.MOVETO] + [MPath.CURVE4] * 6 + [MPath.CLOSEPOLY]
    ax.add_patch(PathPatch(MPath(verts, codes), fc="black", ec="black", lw=lw(0.03)))


def draw_rest(ax, x, base, value, dotted):
    from matplotlib.patches import Circle, Rectangle
    if value == 4.0:
        ax.add_patch(Rectangle((x - 0.6, base + 2.5), 1.2, 0.5, fc="black", ec="none"))
    elif value == 2.0:
        ax.add_patch(Rectangle((x - 0.6, base + 2.0), 1.2, 0.5, fc="black", ec="none"))
    elif value == 1.0:
        stroke(ax, [(-0.25, 3.55), (0.4, 2.8)], [0.12, 0.42], x, base, 4)
        stroke(ax, [(0.4, 2.8), (-0.2, 2.1)], [0.16, 0.46], x, base, 4)
        stroke(ax, [(-0.2, 2.1), (0.4, 1.4)], [0.46, 0.16], x, base, 4)
        stroke(ax, [(0.4, 1.4), (-0.15, 1.2), (-0.25, 0.8), (0.15, 0.4)],
               [0.16, 0.36, 0.32, 0.1], x, base, 6)
    else:
        n_hooks = FLAG_COUNT[value]
        slope = 0.3
        top = 2.75 if n_hooks < 3 else 3.75
        length = 1.9 + 1.0 * (n_hooks - 1)
        line(ax, x + 0.5, base + top, x + 0.5 - slope * length, base + top - length, 0.13)
        for k in range(n_hooks):
            hy = top - k * 1.0
            hx = 0.5 - slope * k * 1.0
            ax.add_patch(Circle((x + hx - 0.8, base + hy - 0.12), 0.25, fc="black", ec="none"))
            stroke(ax, [(hx - 0.8, hy - 0.3), (hx - 0.35, hy - 0.35), (hx, hy)],
                   [0.14, 0.12, 0.12], x, base, 6)
    if dotted:
        ax.add_patch(Circle((x + 1.0, base + 2.5), 0.17, fc="black", ec="none"))


def draw_notes(ax, piece, x, base, bottom):
    from matplotlib.patches import Circle, Ellipse
    value = piece["value"]
    for head in piece["heads"]:
        hx, hy = x + head["dx"], base + head["y"]
        if value == 4.0:
            ax.add_patch(Ellipse((hx, hy), 1.6, 0.98, fc="black", ec="none"))
            ax.add_patch(Ellipse((hx, hy), 0.78, 0.56, angle=-55, fc="white", ec="none"))
        else:
            ax.add_patch(Ellipse((hx, hy), HEAD_W, HEAD_H, angle=20, fc="black", ec="none"))
            if value == 2.0:
                ax.add_patch(Ellipse((hx, hy), 0.95, 0.38, angle=28, fc="white", ec="none"))
        if head.get("acc"):
            (draw_sharp if head["acc"] == "sharp" else draw_natural)(ax, x + head["acc_x"], hy)

    half = HEAD_W / 2 + 0.35
    for level in range(-1, math.floor(min(h["y"] for h in piece["heads"])) - 1, -1):
        hs = [h for h in piece["heads"] if h["y"] <= level]
        if hs:
            line(ax, x + min(h["dx"] for h in hs) - half, base + level,
                 x + max(h["dx"] for h in hs) + half, base + level, 0.12)
    for level in range(5, math.floor(max(h["y"] for h in piece["heads"])) + 1):
        hs = [h for h in piece["heads"] if h["y"] >= level]
        if hs:
            line(ax, x + min(h["dx"] for h in hs) - half, base + level,
                 x + max(h["dx"] for h in hs) + half, base + level, 0.12)

    if value < 4.0:
        sx = x + piece["stem_x"]
        line(ax, sx, base + piece["stem"][0], sx, base + piece["stem"][1], 0.12)
        for k in range(piece["flags"]):
            draw_flag(ax, sx, base + piece["stem"][1], piece["up"], k)
    if piece["dotted"]:
        dot_ys = {h["y"] + (0.5 if float(h["y"]).is_integer() else 0) for h in piece["heads"]}
        for dy in dot_ys:
            ax.add_patch(Circle((x + piece["dot_x"], base + dy), 0.17, fc="black", ec="none"))


def tie_side(piece, head):
    heads = piece["heads"]
    if len(heads) > 1 and head is heads[-1]:
        return 1
    if len(heads) > 1 and head is heads[0]:
        return -1
    return -1 if piece["up"] else 1


def draw_time_sig(ax, x, base, num, den):
    for text, yc in ((str(num), 3.0), (str(den), 1.0)):
        ax.text(x, base + yc, text, ha="center", va="center", fontsize=2.9 * SPACE_PT,
                fontweight="bold", family="DejaVu Serif")


# ---------------------------------------------------------------- page assembly
def render(data, grid, clef_mode, out_path, show):
    import matplotlib.pyplot as plt

    notes = load_notes(data)
    try:
        bpm = float(data["bpm"])
    except (KeyError, TypeError, ValueError):
        bpm = float("nan")
    if not math.isfinite(bpm) or bpm <= 0:
        raise SystemExit("JSON has no valid 'bpm'")
    num, den, bar_ticks = read_meter(data, grid)
    ticks = to_ticks(notes, bpm, grid)
    clefs = pick_staves(ticks, clef_mode)
    n_bars = max(1, math.ceil(max((t[1] for t in ticks), default=0) / bar_ticks))

    pieces = []
    for staff, clef in enumerate(clefs):
        if len(clefs) == 1:
            mine = ticks
        elif clef == "treble":
            mine = [t for t in ticks if t[2] >= GRAND_SPLIT]
        else:
            mine = [t for t in ticks if t[2] < GRAND_SPLIT]
        staff_pieces = make_pieces(to_chords(mine), staff, bar_ticks, n_bars, grid)
        mark_accidentals(staff_pieces)
        for piece in staff_pieces:
            layout_piece(piece, CLEF_BOTTOM[clef])
        pieces += staff_pieces

    by_bar = [[] for _ in range(n_bars)]
    for piece in pieces:
        by_bar[piece["bar"]].append(piece)
    bar_layouts = [layout_bar(by_bar[b], b * bar_ticks, bar_ticks, grid) for b in range(n_bars)]

    # break into systems and justify
    def prefix(sys_idx):
        return 5.0 + (2.8 if sys_idx == 0 else 0.0)

    systems, current, used = [], [], prefix(0)
    for b, (_, width) in enumerate(bar_layouts):
        if current and used + width > LINE_LEN:
            systems.append(current)
            current, used = [], prefix(len(systems))
        current.append(b)
        used += width
    systems.append(current)

    bar_x, bar_scale, bar_sys, sys_end = {}, {}, {}, []
    for s, bars in enumerate(systems):
        natural = sum(bar_layouts[b][1] for b in bars)
        avail = LINE_LEN - prefix(s)
        scale = avail / natural if (s < len(systems) - 1 or natural / avail > 0.7) else 1.0
        scale = min(max(scale, 1.0), 1.8)
        x = prefix(s)
        for b in bars:
            bar_x[b], bar_scale[b], bar_sys[b] = x, scale, s
            x += bar_layouts[b][1] * scale
        sys_end.append(x)
    for piece in pieces:
        b = piece["bar"]
        if piece["whole_bar"]:
            piece["x"] = bar_x[b] + bar_layouts[b][1] * bar_scale[b] / 2
        else:
            piece["x"] = bar_x[b] + bar_layouts[b][0][piece["start"]] * bar_scale[b]

    # vertical placement
    sys_bases, y = [], -7.0
    for s, bars in enumerate(systems):
        mine = [p for p in pieces if bar_sys[p["bar"]] == s]
        clef_top, clef_bot = (8.4, -2.0) if clefs[0] == "treble" else (6.2, -0.5)
        top = max(max([p["top"] for p in mine if p["staff"] == 0], default=4.0) + 2.0, clef_top)
        bot0 = min(min([p["bot"] for p in mine if p["staff"] == 0], default=0.0), clef_bot)
        base0 = y - top
        bases = [base0]
        if len(clefs) == 2:
            top1 = max([p["top"] for p in mine if p["staff"] == 1], default=4.0)
            bot1 = min([p["bot"] for p in mine if p["staff"] == 1], default=0.0)
            bases.append(base0 - max(10.0, top1 - bot0 + 1.5))
            low = bases[1] + min(bot1, -1.0)
        else:
            low = base0 + min(bot0, -1.0)
        sys_bases.append(bases)
        y = low - 2.5
    y_min = y + 1.0
    x_max = max(max(sys_end), LINE_LEN) + 1.0
    x_min = -2.0 if len(clefs) == 2 else -0.5

    fig = plt.figure(figsize=((x_max - x_min) * SPACE_IN, -y_min * SPACE_IN))
    ax = fig.add_axes([0, 0, 1, 1])
    ax.set_xlim(x_min, x_max)
    ax.set_ylim(y_min, 0)
    ax.set_aspect("equal")
    ax.axis("off")

    title = f"{data.get('source', '')}  |  {bpm:g} BPM"
    try:
        title += f"  |  note F1 = {float(data['metrics']['note']['f1']):.3f}"
    except (KeyError, TypeError, ValueError):
        pass
    ax.text((x_min + x_max) / 2, -1.5, title, ha="center", va="center", fontsize=2.0 * SPACE_PT)
    ax.text((x_min + x_max) / 2, -3.7, f"Detected notes, quantized to a {GRIDS[grid]}-note grid",
            ha="center", va="center", fontsize=1.45 * SPACE_PT, color="0.35")

    for s, bars in enumerate(systems):
        bases = sys_bases[s]
        x_start = 0.0
        for staff, clef in enumerate(clefs):
            base = bases[staff]
            for k in range(5):
                line(ax, x_start, base + k, sys_end[s], base + k, 0.1)
            (draw_treble_clef if clef == "treble" else draw_bass_clef)(ax, x_start + 0.6, base)
            if s == 0:
                draw_time_sig(ax, prefix(0) - 2.6, base, num, den)
        y_top, y_bot = bases[0] + 4, bases[-1]
        line(ax, x_start, y_bot, x_start, y_top, 0.13)
        if len(clefs) == 2:
            draw_brace(ax, x_start - 0.45, y_top, y_bot)
        for b in bars:
            right = bar_x[b] + bar_layouts[b][1] * bar_scale[b]
            if b == n_bars - 1:
                line(ax, right - 0.75, y_bot, right - 0.75, y_top, 0.13)
                line(ax, right - 0.2, y_bot, right - 0.2, y_top, 0.45)
            else:
                line(ax, right, y_bot, right, y_top, 0.13)
        if s > 0:
            ax.text(x_start, bases[0] + (7.6 if clefs[0] == "treble" else 5.4), str(bars[0] + 1),
                    ha="left", va="center", fontsize=1.25 * SPACE_PT, style="italic")
    ax.text(prefix(0) - 0.5, sys_bases[0][0] + 6.8, f"\u2669 = {bpm:g}", ha="left", va="center",
            fontsize=1.7 * SPACE_PT, fontweight="bold")
    if not ticks:
        ax.text((prefix(0) + sys_end[0]) / 2, sys_bases[0][0] + 6.8, "No notes detected",
                ha="center", va="center", fontsize=1.7 * SPACE_PT, color="tab:red")

    for piece in pieces:
        base = sys_bases[bar_sys[piece["bar"]]][piece["staff"]]
        if piece["pitches"]:
            draw_notes(ax, piece, piece["x"], base, CLEF_BOTTOM[clefs[piece["staff"]]])
        elif piece["whole_bar"]:
            draw_rest(ax, piece["x"], base, 4.0, False)
        else:
            draw_rest(ax, piece["x"], base, piece["value"], piece["dotted"])

    for piece in pieces:
        nxt = piece["tie_to"]
        if not nxt:
            continue
        s1, s2 = bar_sys[piece["bar"]], bar_sys[nxt["bar"]]
        base1 = sys_bases[s1][piece["staff"]]
        base2 = sys_bases[s2][nxt["staff"]]
        next_heads = {head["midi"]: head for head in nxt["heads"]}
        for head in piece["heads"]:
            if head["midi"] not in nxt["tied_from"]:
                continue
            head2 = next_heads[head["midi"]]
            sgn = tie_side(piece, head)
            x1 = piece["x"] + max(h["dx"] for h in piece["heads"]) + HEAD_W / 2 + 0.1
            if piece["dotted"]:
                x1 = piece["x"] + piece["dot_x"] + 0.3
            x2 = nxt["x"] + min(h["dx"] for h in nxt["heads"]) - HEAD_W / 2 - 0.1
            if s1 == s2:
                draw_tie(ax, x1, x2, base1 + head["y"] + sgn * 0.45, sgn)
            else:
                draw_tie(ax, x1, sys_end[s1] - 0.4, base1 + head["y"] + sgn * 0.45, sgn)
                draw_tie(ax, max(x2 - 3.0, prefix(s2) - 0.6), x2,
                         base2 + head2["y"] + sgn * 0.45, sgn)

    fig.savefig(out_path, dpi=150, facecolor="white")
    if show:
        plt.show()
    plt.close(fig)
    return clefs, (num, den), pieces, n_bars


def listing(clefs, pieces, n_bars):
    """ASCII bar-by-bar summary (the MATLAB console can't always print music symbols)."""
    labels = {"treble": "T", "bass": "B"}
    lines = []
    for b in range(n_bars):
        parts = []
        for staff, clef in enumerate(clefs):
            tokens = []
            for p in (p for p in pieces if p["bar"] == b and p["staff"] == staff):
                if p["whole_bar"]:
                    tokens.append("rest(bar)")
                    continue
                code = VALUE_CODES[p["value"]] + ("." if p["dotted"] else "")
                tied = p["tie_to"]["tied_from"] if p["tie_to"] else set()
                name = "+".join(midi_name(m) + ("~" if m in tied else "")
                for m in p["pitches"]) if p["pitches"] else "rest"
                tokens.append(f"{name}({code})")
            text = " ".join(tokens)
            parts.append(f"{labels[clef]}: {text}" if len(clefs) > 1 else text)
        lines.append(f"  Bar {b + 1:>3} | " + " | ".join(parts))
    return lines


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("json_path", type=Path)
    parser.add_argument("--out", type=Path, help="PNG path (default: next to the JSON)")
    parser.add_argument("--grid", type=float, default=0.25,
                        help="quantization grid in beats: 1, 0.5, 0.25 (16th, default) or 0.125")
    parser.add_argument("--clef", choices=("auto", "treble", "bass", "grand"), default="auto")
    parser.add_argument("--show", action="store_true", help="also open a window")
    args = parser.parse_args()
    if args.grid not in GRIDS:
        parser.error("--grid must be 1, 0.5, 0.25 or 0.125")
    if not args.show:
        matplotlib.use("Agg")

    data = json.loads(args.json_path.read_bytes().decode("utf-8", errors="replace"))
    out_path = args.out or args.json_path.with_name(
        args.json_path.stem.replace("_notes", "") + "_sheet_music.png")
    clefs, (num, den), pieces, n_bars = render(data, args.grid, args.clef, out_path, args.show)

    staff_desc = "grand staff" if len(clefs) == 2 else f"{clefs[0]} clef"
    print(f"\nSheet music ({float(data['bpm']):g} BPM, {num}/{den}, {GRIDS[args.grid]}-note grid, "
          f"{staff_desc})")
    print("\n".join(listing(clefs, pieces, n_bars)))
    print(f"Saved {out_path}")


if __name__ == "__main__":
    main()
