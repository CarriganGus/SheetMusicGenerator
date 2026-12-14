function result = transcribe_main(wavPath, midiPath)

% Find note starts, pitches, and end times.
% Compare against the MIDI reference if available.
% Save notes as JSON for the piano roll and sheet music.

hopLen        = 512;  % shared STFT hop (onset + pitch)
tolSec        = 0.05;  % onset match tolerance
minNoteDur    = 0.08;  % drop notes shorter than this
showOnsetPlot = false;

matlabDir  = fileparts(mfilename('fullpath'));
rootDir    = fileparts(matlabDir);
dataDir    = fullfile(rootDir, 'data');
resultsDir = fullfile(rootDir, 'results');
pyScript   = fullfile(rootDir, 'python', 'render_piano_roll.py');
sheetScript = fullfile(rootDir, 'python', 'render_sheet_music.py');
addpath(matlabDir);

%% Select files
if nargin < 1
    wavPath = '';
end
interactive = isempty(wavPath);
if interactive
    [wavName, wavDir] = uigetfile('*.wav', 'Select a WAV recording', fullfile(dataDir, 'audio'));
    if isequal(wavName, 0)
        error('transcribe_main:cancelled', 'No WAV file selected.');
    end
    wavPath = fullfile(wavDir, wavName);
end
if ~isfile(wavPath)
    error('transcribe_main:fileNotFound', 'File not found: %s', wavPath);
end
[wavFolder, baseName, wavExt] = fileparts(wavPath);

if nargin < 2
    midiPath = find_midi(dataDir, wavFolder, baseName);
    if isempty(midiPath) && interactive
        [midiName, midiDir] = uigetfile('*.mid', 'Select reference MIDI (Cancel to skip)', ...
            fullfile(dataDir, 'midi'));
        if ~isequal(midiName, 0)
            midiPath = fullfile(midiDir, midiName);
        end
    end
end
hasRef = ~isempty(midiPath);
fprintf('Audio: %s\n', wavPath);
if hasRef
    fprintf('MIDI:  %s\n', midiPath);
else
    fprintf('MIDI:  none (skipping evaluation)\n');
end

%% Onset detection
[onsetTimes, onsetInfo] = onset_detection(wavPath, showOnsetPlot);

%% Pitch detection
pitchOut = freq_analysis(wavPath, struct( ...
    'onsetTimes', onsetTimes, ...
    'keepSTFT', false));

%% Turn the frame detections into notes with start and end times
audioInfo = audioinfo(wavPath);
fs = onsetInfo.fs;
hopLen = pitchOut.params.H;

estNotes = segment_notes(pitchOut, fs, ...
    audioInfo.Duration, minNoteDur);

fprintf('\n%d onsets -> %d notes\n', numel(onsetTimes), size(estNotes, 1));

%% Evaluate against MIDI
refNotes = zeros(0, 3);
midiInfo = [];
metrics  = [];
if hasRef
    [refNotes, midiInfo] = read_midi_notes(midiPath);
    onsetRes = evaluate_onsets(estNotes(:,1), refNotes(:,1), tolSec, true);
    noteRes  = evaluate_notes(estNotes, refNotes, tolSec, true);
    
    % Check end times only for notes that matched in both onset and pitch
    offsetRes = evaluate_offsets(estNotes, refNotes, noteRes.matchPairs);
    
    pairIdx  = onsetRes.matchPairs;
    pitchAcc = mean(estNotes(pairIdx(:,1), 3) == refNotes(pairIdx(:,2), 3));
   
    
    % Average onset F1, pitch accuracy, and offset accuracy for the partial-credit score
    partialScore = (onsetRes.f1 + pitchAcc + ...
            offsetRes.accuracy) / 3;

    strictAccuracy = offsetRes.numCorrect / ...
        (noteRes.numRef + noteRes.FP);

    fprintf('\n--- Overall Transcription Results ---\n');
    fprintf('Partial-credit score: %.2f%%\n', 100*partialScore);
    fprintf('Strict accuracy: %.2f%%\n', 100*strictAccuracy);

    % Store evaluation metrics
    metrics = struct( ...
        'onset', struct('precision', onsetRes.precision, ...
                'recall', onsetRes.recall, ...
                'f1', onsetRes.f1, ...
                'meanErr_ms', 1000*onsetRes.meanErr), ...
        'note', struct('precision', noteRes.precision, ...
                'recall', noteRes.recall, ...
                'f1', noteRes.f1), ...
        'offset', struct('accuracy', offsetRes.accuracy, ...
                'meanErr_ms', 1000*offsetRes.meanErr, ...
                'meanAbsErr_ms', 1000*offsetRes.meanAbsErr, ...
                'maxAbsErr_ms', 1000*offsetRes.maxAbsErr), ...
        'partialScore', partialScore, ...
        'strictAccuracy', strictAccuracy, ...
        'tolSec', tolSec);
end

%% Tempo and meter
bpmVal = get_bpm(midiInfo, baseName, interactive);
if isempty(midiInfo)
    timeSig = [4 4];
else
    timeSig = midiInfo.timeSig;
end

%% Summary figure
plot_summary(pitchOut, onsetTimes, estNotes, refNotes, [baseName wavExt]);

%% Export JSON
if ~isfolder(resultsDir)
    mkdir(resultsDir);
end
exportData = struct('source', [baseName wavExt], 'fs', onsetInfo.fs, 'hop', hopLen, ...
    'bpm', bpmVal, 'timeSig', timeSig, ...
    'estNotes', notes_to_struct(estNotes), 'refNotes', notes_to_struct(refNotes), ...
    'metrics', metrics);
jsonPath = fullfile(resultsDir, [baseName '_notes.json']);
fid = fopen(jsonPath, 'w');
fprintf(fid, '%s', jsonencode(exportData, 'PrettyPrint', true));
fclose(fid);
fprintf('\nSaved %s\n', jsonPath);

%% Piano roll (Python)
pngPath = fullfile(resultsDir, [baseName '_piano_roll.png']);
pyCmd = sprintf('"%s" "%s" "%s" --out "%s"', find_python(), pyScript, jsonPath, pngPath);
[pyStatus, pyOut] = system(pyCmd);
if pyStatus ~= 0
    warning('transcribe_main:python', 'Piano roll failed:\n%s', pyOut);
    pngPath = '';
else
    fprintf('%s', pyOut);
    figure('Name', 'Piano roll');
    image(imread(pngPath));
    axis image off;
end


%% Sheet music (Python)
sheetPath = fullfile(resultsDir, [baseName '_sheet_music.png']);
sheetCmd = sprintf('"%s" "%s" "%s" --out "%s"', find_python(), sheetScript, jsonPath, sheetPath);
[sheetStatus, sheetOut] = system(sheetCmd);
if sheetStatus ~= 0
    warning('transcribe_main:sheetMusic', 'Sheet music failed:\n%s', sheetOut);
    sheetPath = '';
else
    fprintf('%s', sheetOut);
    figure('Name', 'Sheet music');
    image(imread(sheetPath));
    axis image off;
end

result = struct('wavPath', wavPath, 'midiPath', midiPath, 'onsetTimes', onsetTimes, ...
    'estNotes', estNotes, 'refNotes', refNotes, 'bpm', bpmVal, 'metrics', metrics, ...
    'jsonPath', jsonPath, 'pngPath', pngPath, 'sheetPath', sheetPath);
end



%% Local functions
function midiPath = find_midi(dataDir, wavFolder, baseName)
[~, category] = fileparts(wavFolder);
candPaths = {fullfile(wavFolder, [baseName '.mid']), ...
             fullfile(dataDir, 'midi', category, [baseName '.mid']), ...
             fullfile(dataDir, 'midi', [baseName '.mid'])};
midiPath = '';
for c = 1:numel(candPaths)
    if isfile(candPaths{c})
        midiPath = candPaths{c};
        return
    end
end
end

function estNotes = segment_notes(out, fs, audioDuration, minNoteDur)

numFrames = numel(out.tFrames);
nb = numel(out.midiAxis);

% Create a logical matrix of detected notes
noteMatrix = false(numFrames, nb);

for i = 1:numFrames
    noteMatrix(i,:) = ismember( ...
        out.midiAxis, out.midiNotes{i});
end

estNotes = zeros(0,3);
hopTime = out.params.H / fs;

% Analyze each MIDI note independently
for k = 1:nb

    pitch = out.midiAxis(k);

    transitions = diff([0; noteMatrix(:,k); 0]);

    starts = find(~isnan(out.noteStarts(:,k)));
    ends = find(transitions == -1) - 1;

    for j = 1:numel(starts)

        % Actual assigned onset timestamp
        t0 = out.noteStarts(starts(j), k);

        % Find the next deactivation of this pitch
        endFrame = ends(find(ends >= starts(j), 1));

        if isempty(endFrame)
            continue;
        end

        t1 = min(out.tFrames(endFrame) + hopTime, ...
                 audioDuration);

        % End the note early if it is struck again
        if j < numel(starts)
            t1 = min(t1, out.noteStarts(starts(j+1), k));
        end

        if (t1 - t0) < minNoteDur
            continue;
        end

        estNotes = [estNotes; t0, t1, pitch];

    end
end

% Sort notes chronologically
estNotes = sortrows(estNotes, 1);

end

function bpmVal = get_bpm(midiInfo, baseName, interactive)
% BPM from MIDI or filename, otherwise ask (default 120)
if ~isempty(midiInfo)
    bpmVal = midiInfo.bpm;
    return
end
nameTok = regexp(baseName, '_(\d{2,3})(_|$)', 'tokens', 'once');
if ~isempty(nameTok)
    bpmVal = str2double(nameTok{1});
    return
end
bpmVal = NaN;
if interactive
    userAns = inputdlg('Tempo (BPM):', 'Tempo', 1, {'120'});
    if ~isempty(userAns)
        bpmVal = str2double(userAns{1});
    end
end
if isnan(bpmVal) || bpmVal <= 0
    warning('transcribe_main:bpm', 'No tempo found; assuming 120 BPM.');
    bpmVal = 120;
end
end

function plot_summary(pitchOut, onsetTimes, estNotes, refNotes, figTitle)
fig = figure('Name', 'Transcription summary', 'Position', [100 100 1000 550]);
imagesc(pitchOut.tFrames, pitchOut.midiAxis, pitchOut.Yh.');
axis xy; colormap(fig, flipud(gray)); hold on;
for k = 1:size(refNotes, 1)
    rectangle('Position', [refNotes(k,1), refNotes(k,3) - 0.5, diff(refNotes(k,1:2)), 1], ...
        'EdgeColor', [0 0.6 0], 'LineStyle', '--', 'LineWidth', 1.5);
end
for k = 1:size(estNotes, 1)
    rectangle('Position', [estNotes(k,1), estNotes(k,3) - 0.4, diff(estNotes(k,1:2)), 0.8], ...
        'EdgeColor', 'r', 'LineWidth', 1.5);
end
if ~isempty(onsetTimes)
    xline(onsetTimes, ':b');
end
legH = [plot(NaN, NaN, 'r-', 'LineWidth', 1.5), ...
        plot(NaN, NaN, '--', 'Color', [0 0.6 0], 'LineWidth', 1.5), ...
        plot(NaN, NaN, ':b')];
legend(legH, {'Detected notes', 'MIDI reference', 'Onsets'}, 'Location', 'northeastoutside');

allPitch = [estNotes(:,3); refNotes(:,3)];
if ~isempty(allPitch)
    pitchTicks = (min(allPitch) - 3):(max(allPitch) + 3);
    ylim(pitchTicks([1 end]) + [-0.5 0.5]);
    yticks(pitchTicks);
    yticklabels(midi_to_name(pitchTicks));
end
xlabel('Time (s)'); ylabel('Pitch');
title(['Harmonic-summed spectrogram + detected notes: ' figTitle], 'Interpreter', 'none');
end

function noteList = notes_to_struct(noteMat)
if isempty(noteMat)
    noteList = [];
    return
end
noteList = struct('onset', num2cell(noteMat(:,1)), 'offset', num2cell(noteMat(:,2)), ...
    'midi', num2cell(noteMat(:,3)), 'name', midi_to_name(noteMat(:,3)));
end

function nameList = midi_to_name(midiVals)
pitchClass = {'C','C#','D','D#','E','F','F#','G','G#','A','A#','B'};
midiVals = midiVals(:);
nameList = cell(numel(midiVals), 1);
for k = 1:numel(midiVals)
    nameList{k} = sprintf('%s%d', pitchClass{mod(midiVals(k), 12) + 1}, floor(midiVals(k)/12) - 1);
end
end

function pyExe = find_python()

% Python order: MATLAB setting, Windows py, then python on PATH
if ispc
    pyExe = 'py';
else
    pyExe = 'python';
end
try
    pyInfo = pyenv;
    if strlength(pyInfo.Executable) > 0
        pyExe = char(pyInfo.Executable);
    end
catch
end
end
