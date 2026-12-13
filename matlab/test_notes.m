function resultsTbl = test_notes()
%TEST_NOTES Batch note-level evaluation of transcribe_main on every WAV/MIDI pair in data/
%   resultsTbl = test_notes
%
%   Writes results/note_results.csv and results/note_results_table.html.
%   Each file's <name>_notes.json and <name>_piano_roll.png also land in results/.
%   A note is correct if its onset is within +/-50 ms of a MIDI onset and its
%   MIDI pitch matches exactly. Pitch accuracy = correct pitch among onset-matched notes.

tolSec     = 0.05;
hopLen     = 512;
matlabDir  = fileparts(mfilename('fullpath'));
dataDir    = fullfile(matlabDir, '..', 'data');
resultsDir = fullfile(matlabDir, '..', 'results');

wavList = dir(fullfile(dataDir, 'audio', '**', '*.wav'));
if isempty(wavList)
    error('No WAV files found under %s', fullfile(dataDir, 'audio'));
end

% Keep transcribe_main's figures off screen during the batch
oldVis = get(groot, 'DefaultFigureVisible');
set(groot, 'DefaultFigureVisible', 'off');
restoreVis = onCleanup(@() set(groot, 'DefaultFigureVisible', oldVis)); %#ok<NASGU>

rowList = [];
onsetTot = [0 0 0];          % TP FP FN
noteTot  = [0 0 0];
pitchHitTot  = 0;
onsetPairTot = 0;
fsVal = NaN;
for f = 1:numel(wavList)
    wavPath = fullfile(wavList(f).folder, wavList(f).name);
    [~, baseName] = fileparts(wavList(f).name);
    [~, category] = fileparts(wavList(f).folder);
    if strcmp(category, 'audio')
        midiPath = fullfile(dataDir, 'midi', [baseName '.mid']);
    else
        midiPath = fullfile(dataDir, 'midi', category, [baseName '.mid']);
    end
    if ~isfile(midiPath)
        warning('No matching MIDI for %s - skipped', wavList(f).name);
        continue
    end
    if isnan(fsVal)
        fsVal = audioinfo(wavPath).SampleRate;
    end

    figsBefore = findall(groot, 'Type', 'figure');
    runRes = transcribe_main(wavPath, midiPath);
    close(setdiff(findall(groot, 'Type', 'figure'), figsBefore));

    onsetRes = evaluate_onsets(runRes.estNotes(:,1), runRes.refNotes(:,1), tolSec, false);
    noteRes  = evaluate_notes(runRes.estNotes, runRes.refNotes, tolSec, false);
    pairIdx  = onsetRes.matchPairs;
    numPitchHit = sum(runRes.estNotes(pairIdx(:,1), 3) == runRes.refNotes(pairIdx(:,2), 3));
    if isempty(pairIdx)
        pitchAcc = NaN;
    else
        pitchAcc = numPitchHit / size(pairIdx, 1);
    end

    newRow = struct('Category', string(category), 'File', string(baseName), ...
        'BPM', round(runRes.bpm), 'NumRef', noteRes.numRef, 'NumDet', noteRes.numDet, ...
        'Onset_F1', onsetRes.f1, 'TP', noteRes.TP, 'FP', noteRes.FP, 'FN', noteRes.FN, ...
        'Precision', noteRes.precision, 'Recall', noteRes.recall, 'F1', noteRes.f1, ...
        'PitchAcc', pitchAcc);
    rowList = [rowList; newRow]; %#ok<AGROW>

    onsetTot     = onsetTot + [onsetRes.TP onsetRes.FP onsetRes.FN];
    noteTot      = noteTot + [noteRes.TP noteRes.FP noteRes.FN];
    pitchHitTot  = pitchHitTot + numPitchHit;
    onsetPairTot = onsetPairTot + size(pairIdx, 1);
end
if isempty(rowList)
    error('No WAV/MIDI pairs were evaluated.');
end
resultsTbl = struct2table(rowList);

%% Overall row (pooled over all files)
[~, ~, onsetF1Tot] = prf(onsetTot);
[noteP, noteR, noteF1] = prf(noteTot);
overallRow = table("ALL", "Overall", NaN, sum(resultsTbl.NumRef), sum(resultsTbl.NumDet), ...
    onsetF1Tot, noteTot(1), noteTot(2), noteTot(3), noteP, noteR, noteF1, ...
    pitchHitTot / max(onsetPairTot, 1), 'VariableNames', resultsTbl.Properties.VariableNames);
resultsTbl = [resultsTbl; overallRow];

rateCols = {'Onset_F1', 'Precision', 'Recall', 'F1', 'PitchAcc'};
resultsTbl{:, rateCols} = round(resultsTbl{:, rateCols}, 3);

%% Display and save
fprintf('\nNote-level results (onset +/-%.0f ms, exact MIDI pitch)\n\n', 1000*tolSec);
disp(resultsTbl);

if ~isfolder(resultsDir)
    mkdir(resultsDir);
end
csvPath  = fullfile(resultsDir, 'note_results.csv');
htmlPath = fullfile(resultsDir, 'note_results_table.html');
writetable(resultsTbl, csvPath);
write_html(resultsTbl, htmlPath, tolSec, 1000*hopLen/fsVal, fsVal);
fprintf('Saved %s\nSaved %s\n', csvPath, htmlPath);
end

%% ------------------------------------------------------------------------
function [precVal, recVal, f1Val] = prf(countVec)
% countVec = [TP FP FN]
precVal = countVec(1) / max(countVec(1) + countVec(2), 1);
recVal  = countVec(1) / max(countVec(1) + countVec(3), 1);
f1Val   = 2*precVal*recVal / max(precVal + recVal, eps);
end

function write_html(resultsTbl, htmlPath, tolSec, hopMs, fsVal)
fid = fopen(htmlPath, 'w');
fprintf(fid, ['<!DOCTYPE html>\n<html>\n<head>\n<meta charset="utf-8">\n<style>\n' ...
  '  body { margin: 0; font-family: Arial, Helvetica, sans-serif; color: #222; background: transparent; }\n' ...
  '  .tbl-wrap { overflow-x: auto; }\n' ...
  '  table { border-collapse: collapse; width: 100%%; font-size: 14px; }\n' ...
  '  caption { caption-side: top; text-align: left; font-weight: bold; font-size: 16px; padding: 0 0 8px 2px; }\n' ...
  '  th, td { padding: 8px 10px; text-align: center; border-bottom: 1px solid #ddd; white-space: nowrap; }\n' ...
  '  th { background: #00274c; color: #fff; font-weight: 600; }\n' ...
  '  td.file { text-align: left; font-family: Consolas, Menlo, monospace; }\n' ...
  '  tbody tr:nth-child(even) { background: #f5f7fa; }\n' ...
  '  tr.overall td { font-weight: bold; background: #ffcb05; border-top: 2px solid #00274c; }\n' ...
  '  .note { font-size: 12px; color: #555; padding: 6px 2px 0; }\n' ...
  '</style>\n</head>\n<body>\n<div class="tbl-wrap">\n<table>\n' ...
  '  <caption>Note Transcription Performance &ndash; Single Notes and C Major Scales</caption>\n' ...
  '  <thead>\n    <tr>\n' ...
  '      <th>File</th><th>BPM</th><th>Notes</th><th>Detected</th><th>Onset F1</th>\n' ...
  '      <th>TP</th><th>FP</th><th>FN</th>\n' ...
  '      <th>Precision</th><th>Recall</th><th>Note F1</th><th>Pitch Acc</th>\n' ...
  '    </tr>\n  </thead>\n  <tbody>\n']);
for k = 1:height(resultsTbl)
    isOverall = resultsTbl.File(k) == "Overall";
    if isOverall
        fprintf(fid, '    <tr class="overall">');
        bpmStr = '&ndash;';
    else
        fprintf(fid, '    <tr>');
        bpmStr = sprintf('%d', resultsTbl.BPM(k));
    end
    fprintf(fid, ['<td class="file">%s</td><td>%s</td><td>%d</td><td>%d</td><td>%s</td>' ...
        '<td>%d</td><td>%d</td><td>%d</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>\n'], ...
        resultsTbl.File(k), bpmStr, resultsTbl.NumRef(k), resultsTbl.NumDet(k), ...
        rate_str(resultsTbl.Onset_F1(k)), resultsTbl.TP(k), resultsTbl.FP(k), resultsTbl.FN(k), ...
        rate_str(resultsTbl.Precision(k)), rate_str(resultsTbl.Recall(k)), ...
        rate_str(resultsTbl.F1(k)), rate_str(resultsTbl.PitchAcc(k)));
end
fprintf(fid, ['  </tbody>\n</table>\n</div>\n' ...
  '<div class="note">Note correct if its onset is within &plusmn;%.0f ms of a MIDI onset and its MIDI pitch matches exactly ' ...
  '(&plusmn;50 cents). Pitch Acc = correct pitch among onset-matched notes. ' ...
  'Onset and pitch STFTs share H = 512 (%.1f ms frame step), f<sub>s</sub> = %.1f kHz.</div>\n' ...
  '</body>\n</html>\n'], 1000*tolSec, hopMs, fsVal/1000);
fclose(fid);
end

function strVal = rate_str(val)
if isnan(val)
    strVal = '&ndash;';
else
    strVal = sprintf('%.3f', val);
end
end
