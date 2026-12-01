%% run_on_wav.m
% Reads a WAV file, runs freq_analysis, plots the results, and prints a rough
% note list. Put this file, freq_analysis.m, and your WAV in the same folder.

clear; clc; close all;

wavFile = 'test_data/testmelody_120.wav';     % change to your file
minNoteDur = 0.10;                 % ignore pitch runs shorter than this (s)

%% Read + analyze (freq_analysis reads the file itself)
[onsetTimes, onsetInfo] = onset_detection(wavFile, true);

out = freq_analysis(wavFile, struct( ...
    'onsetTimes', onsetTimes));     % pass a struct as 2nd arg to override defaults
% e.g. out = freq_analysis(wavFile, struct('Nh', 4, 'zpFactor', 1));

[x, fs] = audioread(wavFile);      % only needed here for the waveform plot
x = mean(x, 2);
fprintf('Read %s: %.2f s at %d Hz\n', wavFile, length(x)/fs, fs);

%% Plots
figure('Name', 'Frequency analysis');

subplot(4,1,1);
plot((0:length(x)-1)/fs, x); grid on;
xlabel('Time (s)'); ylabel('Amplitude'); title('Waveform');

subplot(4,1,2);
imagesc(out.tFrames, out.midiAxis, out.Yc.'); axis xy; colorbar;
xlabel('Time (s)'); ylabel('MIDI'); title('Semitone-pooled log spectrogram');

subplot(4,1,3);
imagesc(out.tFrames, out.midiAxis, out.Yh.'); axis xy; colorbar;
xlabel('Time (s)'); ylabel('MIDI'); title('After harmonic summation');

%% Detection Plots (works for multiple notes)
subplot(4,1,4);
hold on;

for i = 1:numel(out.tFrames)

    notes = out.midiNotes{i};

    plot(out.tFrames(i) * ones(size(notes)), ...
         notes, 'b.');

end

for t = onsetTimes(:).'
    xline(t, 'r--');
end

[rows, cols] = find(~isnan(out.noteStarts));

for j = 1:numel(rows)

    plot(out.noteStarts(rows(j), cols(j)), ...
         out.midiAxis(cols(j)), ...
         'rx', 'MarkerSize', 8, 'LineWidth', 2);

end

grid on;
xlabel('Time (s)');
ylabel('MIDI pitch');
title('Detected notes per frame');
ylim([out.midiAxis(1)-1, out.midiAxis(end)+1]);
hold off;

%% Rough polyphonic note list

numFrames = numel(out.tFrames);
nb = numel(out.midiAxis);

% Create a logical matrix of detected notes
noteMatrix = false(numFrames, nb);

for i = 1:numFrames

    noteMatrix(i,:) = ismember( ...
        out.midiAxis, out.midiNotes{i});

end

names = {'C','C#','D','D#','E','F', ...
         'F#','G','G#','A','A#','B'};

noteList = [];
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

        t1 = min(out.tFrames(endFrame) + hopTime, ...
                 length(x)/fs);

        % End the note early if it is struck again
        if j < numel(starts)
            t1 = min(t1, out.noteStarts(starts(j+1), k));
        end

        if (t1 - t0) < minNoteDur
            continue;
        end

        noteList = [noteList; t0, t1, pitch];

    end
end

% Sort notes chronologically
if ~isempty(noteList)
    noteList = sortrows(noteList, 1);
end

% Print detected notes
fprintf('\n  Start(s)  End(s)   MIDI  Note\n');

for i = 1:size(noteList, 1)

    t0 = noteList(i,1);
    t1 = noteList(i,2);
    pitch = noteList(i,3);

    fprintf('  %7.3f  %7.3f   %3d   %s%d\n', ...
        t0, t1, pitch, ...
        names{mod(pitch,12)+1}, floor(pitch/12)-1);

end


%% ------------------------- Local functions (must stay at the end of the script) -------------------------

function out = freq_analysis(x, fs, opts)
%FREQ_ANALYSIS  Long-window STFT pitch analysis (frequency section only).
%
%   out = freq_analysis('song.wav')          % reads the WAV file for you
%   out = freq_analysis('song.wav', opts)
%   out = freq_analysis(x, fs)               % or pass samples directly
%   out = freq_analysis(x, fs, opts)
%
%   Steps (per the "Frequency" and "Segment Notes" sections of the write-up):
%     1. optional highpass filter
%     2. zero-pad N/2 so frame m is centered at t_m = m*H/fs
%     3. long-window STFT
%     4. semitone pooling   Y_LF(n,b) = sum_{k in P(b)} |X(n,k)|^2
%     5. log compression + harmonic summation
%     6. per-frame MIDI pitch = argmax_b Y~(n,b)
%
%   Inputs
%     x     audio vector (mono)
%     fs    sampling rate (Hz)
%     opts  (optional) struct; any field can be omitted:
%           N          window length                    [4096]
%           H          hop in samples                   [round(fs/100) = 441 @ 44.1k]
%                      ** must equal the hop used by the onset STFT **
%           zpFactor   Nfft = zpFactor*N                [4]  (1 = exactly as in report)
%           Nh         harmonics in harmonic summation  [5]
%           gammaLog   log-compression factor (>1)      [1000]
%           hpCutoff   highpass cutoff Hz ([] = off)    [60]
%           minMidi    lowest pitch searched            [36]  (C2)
%           maxMidi    highest pitch searched           [96]  (C7)
%           gateRel    voiced if energy > gateRel*max   [0.02]
%           keepSTFT   return the full complex STFT     [true]
%
%   Output struct "out"
%     tFrames    numFrames x 1   frame times (s), t_m = m*H/fs   <- shared time grid
%     midiAxis   1 x nb          MIDI number for each semitone column
%     Y_LF       numFrames x nb  semitone-pooled power spectrogram
%     Yc         numFrames x nb  log-compressed Y_LF
%     Yh         numFrames x nb  harmonic-summed salience Y~
%     midiFrame  numFrames x 1   detected MIDI pitch (NaN where unvoiced)
%     f0Hz       numFrames x 1   detected f0 in Hz (NaN where unvoiced)
%     voiced     numFrames x 1   logical gate
%     X, fk      full STFT (numFrames x nBins) and bin frequencies (Hz), if keepSTFT
%     params     the parameters actually used (for logging / merging)

    %% 0. Input handling: filename or raw samples
    if ischar(x) || isstring(x)
        if nargin >= 2 && isstruct(fs)
            opts = fs;                       % freq_analysis('file.wav', opts)
        else
            opts = struct();
        end
        [x, fs] = audioread(char(x));        % read the WAV file
    elseif nargin < 3
        opts = struct();
    end
    if size(x, 2) > 1
        x = mean(x, 2);                      % stereo -> mono
    end
    x = x(:);
    p = setDefaults(opts, fs);

    %% 1. Highpass filter (zero-phase so timing is not shifted)
    if ~isempty(p.hpCutoff)
        try
            [bh, ah] = butter(4, p.hpCutoff/(fs/2), 'high');
            x = filtfilt(bh, ah, x);
        catch
            warning('freq_analysis:noToolbox', ...
                'Signal Processing Toolbox not found; skipping highpass filter.');
        end
    end

    %% 2-3. Zero-padded long-window STFT
    N    = p.N;
    H    = p.H;
    Nfft = p.zpFactor * N;
    nBins = Nfft/2 + 1;

    xp        = [zeros(N/2, 1); x; zeros(N, 1)];
    numFrames = floor(length(x)/H) + 1;
    w         = 0.5 - 0.5*cos(2*pi*(0:N-1)'/N);      % periodic Hann (no toolbox needed)

    X = zeros(numFrames, nBins);
    for m = 0:numFrames-1
        seg = xp(m*H + (1:N)) .* w;
        Xm  = fft(seg, Nfft);
        X(m+1, :) = Xm(1:nBins).';
    end
    tFrames = (0:numFrames-1)' * H / fs;
    fk      = (0:nBins-1) * fs / Nfft;

    %% 4. Semitone pooling:  P(b) = {k : Bin(f_k) = b},  Bin(f) = floor(12*log2(f/440)+69.5)
    fLo   = 440 * 2.^((p.minMidi - 0.5 - 69)/12);
    fHi   = 440 * 2.^((p.maxMidi + 0.5 - 69)/12);
    kIdx  = find(fk >= fLo & fk < fHi);
    bMidi = floor(12*log2(fk(kIdx)/440) + 69.5);
    nb    = p.maxMidi - p.minMidi + 1;
    bIdx  = min(max(bMidi - p.minMidi + 1, 1), nb);  % clamp for floating-point edge cases

    Pmat = sparse(bIdx, 1:numel(kIdx), 1, nb, numel(kIdx));   % nb x K
    Y_LF = abs(X(:, kIdx)).^2 * Pmat.';                       % numFrames x nb

    %% 5. Log compression + harmonic summation
    Yn = Y_LF / max(max(Y_LF(:)), eps);
    Yc = log(1 + p.gammaLog * Yn);

    shifts = round(12*log2(1:p.Nh));                  % [0 12 19 24 28 ...]
    Ypad   = [Yc, zeros(numFrames, max(shifts))];
    Yh     = zeros(size(Yc));
    for h = 1:p.Nh
        Yh = Yh + Ypad(:, (1:nb) + shifts(h));
    end


%% 6. Polyphonic pitch detection

frameEnergy = sum(Y_LF, 2);
voiced = frameEnergy > p.gateRel * max(frameEnergy);

midiAxis = p.minMidi:p.maxMidi;
[numFrames, nb] = size(Yh);

midiNotes = cell(numFrames, 1);

% Detection parameters
relativeThreshold = 0.65;
fundamentalThreshold = 0.30;
onsetThreshold = 0.20;
continuationThreshold = 0.20;
releaseFrames = 2;

% Note tracking variables
activeNotes = false(1, nb);
peakEnergy = zeros(1, nb);
lowEnergyCount = zeros(1, nb);
risingEnergy = zeros(1,nb);
noteStarts = nan(numFrames, nb);
lastOnset = nan(1, nb);


% Comment Later
onsetTolerance = 0.05;

nearestOnset = nan(numFrames, 1);

for i = 1:numFrames

    [distance, idx] = min(abs(p.onsetTimes - tFrames(i)));

    if ~isempty(distance) && distance <= onsetTolerance
        nearestOnset(i) = p.onsetTimes(idx);
    end

end

nearOnset = ~isnan(nearestOnset);


% Per-note positive spectral flux
Yflux = max(0, diff([zeros(1, nb); Yh], 1, 1));

for i = 1:numFrames

    % Current harmonic and fundamental energies
    yh = Yh(i,:);
    yc = Yc(i,:);
    flux = Yflux(i,:);

    % Find local peaks in Yh
    [~, locs] = findpeaks([0, yh, 0], ...
        'MinPeakHeight', 0.05 * max(yh));

    locs = locs - 1;

    isPeak = false(1, nb);
    isPeak(locs) = true;

    % Include strong neighboring notes
    %for k = locs(:).'
        %neighbors = [k-1, k+1];
        %neighbors = neighbors(neighbors >= 1 & neighbors <= nb);

        
        %strongNeighbors = yh(neighbors) >= 0.8 * yh(k);

        %isPeak(neighbors(strongNeighbors)) = true;
    %end

    % Conditions for detecting new notes
    isStrong = yh >= relativeThreshold * max(yh);

    hasFundamental = yc >= fundamentalThreshold * max(yc);

    hasOnset = flux >= onsetThreshold * yh & flux > 0;

    % Activate new notes
    ycRise = yc - Yc(max(1, i-2), :);
    hasFundamentalAttack = ycRise > 0 & ycRise >= 0.50 * yc;

    ycLeft  = [-Inf, yc(1:end-1)];
    ycRight = [yc(2:end), -Inf];
    isFundamentalPeak = yc > ycLeft & yc > ycRight;

    newNotes = ~activeNotes & isPeak & isStrong & hasFundamental ...
        & (hasOnset | (nearOnset(i) & hasFundamentalAttack & isFundamentalPeak)) ...
        & voiced(i);

    % Count consecutive increases in Yh
    isRising = flux > 0;

    risingEnergy(activeNotes & isRising) = ...
        risingEnergy(activeNotes & isRising) + 1;

    risingEnergy(~activeNotes | ~isRising) = 0;

% Assign onset times
    if nearOnset(i)

        repeatedNotes = activeNotes ...
            & risingEnergy >= 3 ...
            & isStrong ...
            & hasFundamental ...
            & hasOnset ...
            & voiced(i) ...
            & lastOnset ~= nearestOnset(i);

        struckNotes = newNotes | repeatedNotes;

        noteStarts(i, struckNotes) = nearestOnset(i);
        lastOnset(struckNotes) = nearestOnset(i);

    else

        noteStarts(i, newNotes) = tFrames(i);

    end

    
    activeNotes(newNotes) = true;

    % Track maximum energy of each active note
    peakEnergy(activeNotes) = max( ...
        peakEnergy(activeNotes), yh(activeNotes));

    % Check whether each active note has decayed
    isWeak = yh < continuationThreshold * peakEnergy;

    % Count consecutive weak frames
    lowEnergyCount(activeNotes & isWeak) = ...
        lowEnergyCount(activeNotes & isWeak) + 1;

    lowEnergyCount(~isWeak) = 0;

    % Deactivate notes that have ended
    endedNotes = activeNotes & ...
                 lowEnergyCount >= releaseFrames;

    activeNotes(endedNotes) = false;
    peakEnergy(endedNotes) = 0;
    lowEnergyCount(endedNotes) = 0;

    % Store all currently active notes
    midiNotes{i} = midiAxis(activeNotes);

end

    %% Package output
    out.tFrames   = tFrames;
    out.midiAxis  = p.minMidi:p.maxMidi;
    out.Y_LF      = Y_LF;
    out.Yc        = Yc;
    out.Yh        = Yh;
    out.midiNotes = midiNotes;
    out.Yflux     = Yflux;
    out.voiced    = voiced;
    out.noteStarts = noteStarts;
    out.nearestOnset = nearestOnset;
    out.nearOnset = nearOnset;

    if p.keepSTFT
        out.X  = X;
        out.fk = fk;
    end
    out.params = p;
end

function p = setDefaults(opts, fs)
    d.N        = 4096;
    d.H        = round(fs/100);     % 441 at 44.1 kHz; override to match the onset STFT
    d.zpFactor = 4;
    d.Nh       = 5;
    d.gammaLog = 1000;
    d.hpCutoff = 60;
    d.minMidi  = 36;
    d.maxMidi  = 96;
    d.gateRel  = 0.02;
    d.keepSTFT = true;
    d.onsetTimes = [];

    p = d;
    f = fieldnames(opts);
    for i = 1:numel(f)
        p.(f{i}) = opts.(f{i});
    end
end
