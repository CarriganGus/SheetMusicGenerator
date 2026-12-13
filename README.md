# Sheet Music Generator

EECS 351 (Digital Signal Processing) term project, University of Michigan.
Project website: https://sites.google.com/umich.edu/music-transcriber/home

Turns a piano recording (WAV) into notes (onset, offset, pitch) using DSP, scores the
result against a MIDI ground truth, and draws it as a piano roll and as sheet music.

## Team
- Oliver Carrigan
- Michael Mojeluk
- Ben Farah
- Joe Murphy

## Quick Demo (about 2 minutes)

**You need:** MATLAB R2021a+ with the Signal Processing Toolbox, and Python 3 with
matplotlib (`py -m pip install -r python/requirements.txt` on Windows,
`pip install -r python/requirements.txt` elsewhere).

1. Open the project's Google Drive folder:
   https://drive.google.com/drive/folders/1H5NcWzkLR54gMpExJXP9cK5Shc0P7yh1?usp=drive_link
   Go to **Checkpoint WAV & MIDI files > Test Pieces** and download `furelise_120.wav` and
   `furelise_120.mid`. If Drive bundles them into a zip, unzip it. Keep both files in the
   **same folder** with their names unchanged, so the MIDI is found automatically.
   (If your copy of this repo includes `data/audio/`, the same files are already in
   `data/audio/` and `data/midi/`.)
2. In MATLAB, open `matlab/transcribe_main.m` and press **Run**. If MATLAB asks, choose
   **Change Folder**. You can also type `transcribe_main` in the Command Window from the
   `matlab/` folder.
3. A file browser opens. Pick the WAV.
   - If a MIDI with the same name is in the WAV's folder (or in `data/midi/`), it is
     used automatically for scoring.
   - If not, a second browser asks for a MIDI. Press **Cancel** to skip scoring and just
     transcribe.
   - With no MIDI and no tempo in the filename (e.g. `song_100.wav`), you are asked for
     the tempo in BPM.
4. Three figures open:
   - **Transcription summary:** spectrogram with detected notes (red), MIDI notes
     (green dashed) and onsets (blue).
   - **Piano roll:** detected notes rounded to a 16th-note grid, drawn over the MIDI.
   - **Sheet music:** the detected notes on a treble, bass or grand staff.

   Scores are printed in the Command Window, and every output is saved in `results/`.

Any WAV works, including the other scales and test pieces in the Drive folder. Without a
MIDI you still get the transcription and sheet music, just no scores. If Python is
missing, MATLAB prints a warning and skips the piano roll and sheet music, but everything
else still runs.

## Pipeline
| Step | File | What it does |
|---|---|---|
| Onsets | `matlab/onset_detection.m` | Log-compressed spectral flux, local-average enhancement, peak picking |
| Pitch | `matlab/freq_analysis.m` | Zero-padded long-window STFT, semitone pooling, harmonic summation, per-pitch note tracking (polyphonic) using energy, fundamental strength and flux, with starts snapped to detected onsets and ends found from energy decay |
| Notes | `matlab/transcribe_main.m` | Turns each pitch's on/off track into notes `[onset, offset, MIDI pitch]` |
| Ground truth | `matlab/read_midi_notes.m` | Reads MIDI into the same note format, plus tempo and time signature |
| Scoring | `matlab/evaluate_onsets.m`, `evaluate_notes.m`, `evaluate_offsets.m` | Onset, note and offset accuracy (see Evaluation) |
| Piano roll | `python/render_piano_roll.py` | Converts seconds to beats, rounds to a grid, plots against the MIDI |
| Sheet music | `python/render_sheet_music.py` | Same rounding, then draws notes, chords, rests, ties and accidentals on staff paper |

## Other Ways to Run
```matlab
transcribe_main('../data/audio/furelise_120.wav')      % no dialogs, MIDI auto-matched
transcribe_main('my_recording.wav', '')                % no dialogs, no scoring
test_notes                                             % batch: every WAV/MIDI pair in data/
test_onsets                                            % batch: onset detection only
```

Python only, from the repo root, on any JSON a MATLAB run has written:
```
py python/render_sheet_music.py results/<name>_notes.json [--grid 0.25] [--clef auto|treble|bass|grand] [--show]
py python/render_piano_roll.py  results/<name>_notes.json [--grid 0.25] [--show]
```
`--grid` is the rounding step in beats (0.25 = 16th note).

## Outputs (`results/`)
- `<name>_notes.json`: detected notes, MIDI notes, tempo, time signature, scores
- `<name>_piano_roll.png`, `<name>_sheet_music.png`
- `note_results.csv` / `.html` (from `test_notes`), `onset_results.csv` / `.html` (from `test_onsets`)

## Evaluation
- **Onsets:** a detected onset is correct if it is within +/-50 ms of a MIDI onset
  (each MIDI onset can be matched once).
- **Notes:** the onset is within +/-50 ms **and** the MIDI pitch matches exactly.
- **Offsets** (for correct notes): within the larger of 50 ms or 20% of the MIDI note's length.
- **Partial-credit score:** average of onset F1, pitch accuracy and offset accuracy.
- **Strict accuracy:** notes with correct onset, pitch and offset, divided by
  (MIDI notes + false detections).

## Sheet Music Simplifications
- Each staff has one rhythm. A note still held when the next note on its staff starts
  is cut there (the piano roll shows the true lengths).
- Sharps only, no key signature.
- Flags instead of beams.

## Repository Layout
```
matlab/            MATLAB code (entry point: transcribe_main.m)
matlab/test_data/  Extra MIDI test files
python/            Piano roll and sheet music drawing
data/audio/        WAV recordings: notes/, scales/, furelise_120.wav
data/midi/         Matching MIDI ground truth
results/           Figures, JSON and score tables
docs/              Report and website material
```

## Data
- **Where to get it:** the full set of recordings (single notes, C major scales and test
  pieces) with matching MIDI is in the Google Drive folder linked above. The audio is
  about 35 MB and is not stored in git; the MIDI files are.
- **Single notes, C major scales and Für Elise** (`furelise_120`): custom made by the
  team, with matching MIDI ground truth.
- **"Nostalgia Loop 2 - Beneath the Stars"** by silverillusionist, Freesound #881654:
  https://freesound.org/s/881654/. No MIDI, so it is transcribed but not scored.
