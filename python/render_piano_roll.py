"""Quantize transcribed notes to a beat grid and draw a piano roll.

Usage:
    python render_piano_roll.py results/<name>_notes.json [--out file.png] [--grid 0.25] [--show]

Input is the JSON written by matlab/transcribe_main.m. Only needs matplotlib.
"""
import argparse
import json
import math
from pathlib import Path

import matplotlib

UMID = "UMID:19301769"
PITCH_CLASS = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
NOTE_VALUES = {4.0: "whole", 3.0: "dotted half", 2.0: "half", 1.5: "dotted quarter",
               1.0: "quarter", 0.75: "dotted eighth", 0.5: "eighth",
               0.375: "dotted 16th", 0.25: "16th", 0.125: "32nd"}


def as_list(val):
    """MATLAB jsonencode gives an object for 1 note and [] for none."""
    if not val:
        return []
    return [val] if isinstance(val, dict) else list(val)


def midi_name(midi):
    return f"{PITCH_CLASS[midi % 12]}{midi // 12 - 1}"


def snap(val, grid):
    return math.floor(val / grid + 0.5) * grid


def quantize(notes, bpm, anchor, grid):
    """Seconds -> beats from the first detected note, snapped to the grid."""
    quantized = []
    for note in notes:
        start_beats = (note["onset"] - anchor) * bpm / 60
        dur_beats = (note["offset"] - note["onset"]) * bpm / 60
        quantized.append({"midi": int(note["midi"]),
                          "start": snap(start_beats, grid),
                          "dur": max(grid, snap(dur_beats, grid))})
    return quantized


def note_value(dur):
    return NOTE_VALUES.get(round(dur, 4), f"{dur:g} beats")


def draw(est_q, ref_q, data, beats_per_bar, out_path, show):
    import matplotlib.pyplot as plt
    from matplotlib.patches import Patch, Rectangle

    fig, ax = plt.subplots(figsize=(12, 5))
    for note in ref_q:
        ax.add_patch(Rectangle((note["start"], note["midi"] - 0.45), note["dur"], 0.9,
                               fill=False, ec="tab:green", ls="--", lw=1.5, zorder=3))
    for note in est_q:
        ax.add_patch(Rectangle((note["start"], note["midi"] - 0.35), note["dur"], 0.7,
                               fc="tab:blue", alpha=0.85, zorder=2))
        ax.text(note["start"] + 0.05, note["midi"], midi_name(note["midi"]),
                va="center", fontsize=8, color="white", zorder=4)

    all_notes = est_q + ref_q
    if all_notes:
        lo = min(n["midi"] for n in all_notes) - 2
        hi = max(n["midi"] for n in all_notes) + 2
        last_beat = max(n["start"] + n["dur"] for n in all_notes)
    else:
        lo, hi, last_beat = 58, 74, beats_per_bar
        ax.text(0.5, 0.5, "No notes detected", transform=ax.transAxes, ha="center")
    total_beats = max(beats_per_bar, math.ceil(last_beat / beats_per_bar) * beats_per_bar)

    for beat in range(int(total_beats) + 1):
        is_bar = beat % beats_per_bar == 0
        ax.axvline(beat, color="0.3" if is_bar else "0.85", lw=1.2 if is_bar else 0.6, zorder=0)
    ax.set_xlim(0, total_beats)
    ax.set_ylim(lo - 0.5, hi + 0.5)
    ax.set_yticks(range(lo, hi + 1))
    ax.set_yticklabels([midi_name(m) for m in range(lo, hi + 1)], fontsize=8)
    ax.set_xticks(range(0, int(total_beats) + 1, int(beats_per_bar)))
    ax.set_xlabel(f"Beats from first note (bar lines every {beats_per_bar:g} beats)")
    ax.set_ylabel("Pitch")

    title = f"{data.get('source', '')}  |  {data['bpm']:g} BPM"
    metrics = data.get("metrics")
    if metrics:
        title += f"  |  note F1 = {metrics['note']['f1']:.3f}"
    ax.set_title(title)

    handles = [Patch(fc="tab:blue", alpha=0.85, label="Detected (quantized)")]
    if ref_q:
        handles.append(Patch(fill=False, ec="tab:green", ls="--", label="MIDI reference"))
    ax.legend(handles=handles, loc="upper left", bbox_to_anchor=(1.01, 1))

    fig.text(0.99, 0.01, UMID, ha="right", va="bottom", fontsize=9)
    fig.tight_layout(rect=(0, 0.03, 1, 1))
    fig.savefig(out_path, dpi=150)
    if show:
        plt.show()
    plt.close(fig)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("json_path", type=Path)
    parser.add_argument("--out", type=Path, help="PNG path (default: next to the JSON)")
    parser.add_argument("--grid", type=float, default=0.25,
                        help="quantization grid in beats (0.25 = 16th note)")
    parser.add_argument("--show", action="store_true", help="also open a window")
    args = parser.parse_args()
    if not args.show:
        matplotlib.use("Agg")

    data = json.loads(args.json_path.read_text())
    est = sorted(as_list(data.get("estNotes")), key=lambda n: n["onset"])
    ref = sorted(as_list(data.get("refNotes")), key=lambda n: n["onset"])
    bpm = float(data["bpm"])
    time_sig = data.get("timeSig") or [4, 4]
    beats_per_bar = time_sig[0] * 4 / time_sig[1]

    anchor = est[0]["onset"] if est else (ref[0]["onset"] if ref else 0.0)
    est_q = quantize(est, bpm, anchor, args.grid)
    ref_q = quantize(ref, bpm, anchor, args.grid)

    print(f"\nQuantized notes ({bpm:g} BPM, grid = {args.grid:g} beat)")
    print(f"  {'Note':<5} {'Start (beat)':>12}   Duration")
    for note in est_q:
        print(f"  {midi_name(note['midi']):<5} {note['start']:>12.2f}   {note_value(note['dur'])}")

    out_path = args.out or args.json_path.with_name(
        args.json_path.stem.replace("_notes", "") + "_piano_roll.png")
    draw(est_q, ref_q, data, beats_per_bar, out_path, args.show)
    print(f"Saved {out_path}")


if __name__ == "__main__":
    main()
