# Sheet Music Generator

EECS 351 (Digital Signal Processing) term project, University of Michigan.

Transcribes monophonic audio recordings into notes (onset, offset, pitch) using
DSP techniques (STFT, spectral flux onset detection, harmonic summation), evaluates
them against MIDI ground truth, and draws the result as a beat-quantized piano roll.

## Team
- Gus Carrigan
- _TBD_
- _TBD_
- _TBD_

## Requirements
- MATLAB R2021a or newer (no toolboxes required; Signal Processing Toolbox is
  used for an optional highpass filter if present)
- Python 3 with matplotlib

```
pip install -r python/requirements.txt
```

On Windows, if `python` opens the Microsoft Store, use `py` instead
(e.g. `py -m pip install -r python/requirements.txt`).

## How to Run
### Full pipeline (MATLAB)
From the `matlab/` folder:

```matlab
transcribe_main                                   % pick a WAV (and MIDI) with dialogs
transcribe_main('../data/audio/scales/Cmaj_120_qrtr_asc.wav')       % MIDI auto-matched
transcribe_main('my_recording.wav', '')           % no MIDI, skip evaluation
```

The matching MIDI is found automatically by base name (same folder as the WAV,
or the matching subfolder of `data/midi/`). Tempo comes from the MIDI file, then
from the filename (e.g. `_120_`), then a prompt.

### Onset detection only (batch)
```matlab
test_onsets       % runs every WAV/MIDI pair in data/, writes results/onset_results.csv
```

### Piano roll only (Python)
From the repo root, after `transcribe_main` has written a JSON file:
```
python python/render_piano_roll.py results/<name>_notes.json [--grid 0.25] [--show]
```
`--grid` is the quantization step in beats (0.25 = 16th note).

## Pipeline
| Step | File | What it does |
|---|---|---|
| Onsets | `matlab/onset_detection.m` | Log-compressed spectral flux, local-average enhancement, peak picking |
| Pitch | `matlab/freq_analysis.m` | Long-window STFT, semitone pooling, harmonic summation, per-frame MIDI pitch |
| Notes | `matlab/transcribe_main.m` | Splits audio at onsets; pitch = most common frame pitch after the attack |
| Ground truth | `matlab/read_midi_notes.m` | Parses MIDI into `[onset, offset, pitch]` |
| Scoring | `matlab/evaluate_onsets.m`, `matlab/evaluate_notes.m` | Onset and note-level precision / recall / F1 |
| Piano roll | `python/render_piano_roll.py` | Converts seconds to beats, rounds to a grid, plots against the MIDI |

Onset and pitch analysis share a 512-sample hop so their frames line up.

## Outputs
Written to `results/`:
- `<name>_notes.json` - detected notes, MIDI notes, tempo, metrics
- `<name>_piano_roll.png` - quantized piano roll
- `onset_results.csv`, `onset_results_table.html` - batch onset results

## Repository Layout
```
matlab/       MATLAB implementation (entry point: transcribe_main.m)
python/       Piano roll rendering
data/audio/   WAV recordings, notes/ and scales/ (not tracked - see Data)
data/midi/    MIDI ground truth, notes/ and scales/ (tracked)
results/      Figures and evaluation output
docs/         Report and website material
```

## Data
Audio files are too large for the repo and are gitignored. Place WAV files in
`data/audio/<category>/` with the same base name as their MIDI file in
`data/midi/<category>/` (e.g. `scales/Cmaj_120_qrtr_asc.wav` <->
`scales/Cmaj_120_qrtr_asc.mid`).

Data sources: _TBD_

## Evaluation
- **Onsets:** a detected onset matches a MIDI onset within +/-50 ms
  (one-to-one matching).
- **Notes:** the onset is within +/-50 ms **and** the MIDI pitch matches exactly.
  Pitch is rounded to the nearest semitone, so this is the same as a +/-50 cent
  tolerance. Offsets are not scored.
- Precision, recall and F1 are reported for both. Pitch accuracy on onset-matched
  notes is also printed, which separates onset errors from pitch errors.
