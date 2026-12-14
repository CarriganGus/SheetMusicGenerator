function out = freq_analysis(x, fs, opts)

% We use a long STFT window to find which notes are playing in each frame.
% Nearby onsets help us tell when a note starts or is played again.
% We track each note's energy to decide when it ends.

%% 0. Input handling: filename or raw samples
    if ischar(x) || isstring(x)
        if nargin >= 2 && isstruct(fs)
            opts = fs;  % freq_analysis('file.wav', opts)
        else
            opts = struct();
        end
        [x, fs] = audioread(char(x));  % read the WAV file
    elseif nargin < 3
        opts = struct();
    end
    if size(x, 2) > 1
        x = mean(x, 2);  % stereo -> mono
    end
    x = x(:);
    p = setDefaults(opts, fs);



%% 1. Highpass filter (zero phase so timing is not shifted)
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
    w         = 0.5 - 0.5*cos(2*pi*(0:N-1)'/N);

    X = zeros(numFrames, nBins);
    for m = 0:numFrames-1
        seg = xp(m*H + (1:N)) .* w;
        Xm  = fft(seg, Nfft);
        X(m+1, :) = Xm(1:nBins).';
    end
    tFrames = (0:numFrames-1)' * H / fs;
    fk      = (0:nBins-1) * fs / Nfft;



%% 4. Add up FFT power for each semitone
    analysisMaxMidi = p.maxMidi + round(12*log2(p.Nh));
    fLo   = 440 * 2.^((p.minMidi - 0.5 - 69)/12);
    fHi = 440 * 2.^((analysisMaxMidi + 0.5 - 69)/12);
    kIdx  = find(fk >= fLo & fk < fHi);
    bMidi = floor(12*log2(fk(kIdx)/440) + 69.5);
    nb = analysisMaxMidi - p.minMidi + 1;
    bIdx  = min(max(bMidi - p.minMidi + 1, 1), nb);

    Pmat = sparse(bIdx, 1:numel(kIdx), 1, nb, numel(kIdx));
    Y_LF = abs(X(:, kIdx)).^2 * Pmat.';


%% 5. Log compression + harmonic summation
    Yn = Y_LF / max(max(Y_LF(:)), eps);
    Yc = log(1 + p.gammaLog * Yn);

    shifts = round(12*log2(1:p.Nh));
    Ypad   = [Yc, zeros(numFrames, max(shifts))];
    Yh     = zeros(size(Yc));
    for h = 1:p.Nh
        Yh = Yh + Ypad(:, (1:nb) + shifts(h));
    end

nb = p.maxMidi - p.minMidi + 1;

Yh = Yh(:,1:nb);
Yc = Yc(:,1:nb);
Y_LF = Y_LF(:,1:nb);




%% 6. Polyphonic pitch detection
frameEnergy = sum(Y_LF, 2);
voiced = frameEnergy > p.gateRel * max(frameEnergy);

midiAxis = p.minMidi:p.maxMidi;
[numFrames, nb] = size(Yh);

midiNotes = cell(numFrames, 1);

% Detection parameters
relativeThreshold = 0.65;
fundamentalThreshold = 0.30;
onsetThreshold = 0.2;
continuationThreshold = 0.01;
releaseFrames = 2;

% Note tracking variables
activeNotes = false(1, nb);
peakEnergy = zeros(1, nb);
lowEnergyCount = zeros(1, nb);
risingEnergy = zeros(1,nb);
noteStarts = nan(numFrames, nb);
lastOnset = nan(1, nb);


% Find the closest detected onset within 50 ms of each frame.
onsetTolerance = 0.05;

nearestOnset = nan(numFrames, 1);

for i = 1:numFrames

    [distance, idx] = min(abs(p.onsetTimes - tFrames(i)));

    if ~isempty(distance) && distance <= onsetTolerance
        nearestOnset(i) = p.onsetTimes(idx);
    end

end

nearOnset = ~isnan(nearestOnset);


% Per note positive spectral flux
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
    for k = locs(:).'
        neighbors = [k-1, k+1];
        neighbors = neighbors(neighbors >= 1 & neighbors <= nb);

        
        strongNeighbors = yh(neighbors) >= 0.8 * yh(k);

        isPeak(neighbors(strongNeighbors)) = true;
    end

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

        fundamentalRise = Y_LF(i,:) > 1.2 * Y_LF(max(1,i-3),:);

        repeatedNotes = activeNotes ...
            & risingEnergy >= 3 ...
            & isStrong ...
            & hasFundamental ...
            & fundamentalRise ...
            & voiced(i) ...
            & lastOnset ~= nearestOnset(i);

        struckNotes = newNotes | repeatedNotes;

        noteStarts(i, struckNotes) = nearestOnset(i);
        lastOnset(struckNotes) = nearestOnset(i);

    else

        noteStarts(i, newNotes) = tFrames(i);

    end

    activeNotes(newNotes) = true;

%% Determining Offset
    % End a note if its energy keeps dropping quickly or stays near zero.
    peakEnergy(activeNotes) = max( ...
        peakEnergy(activeNotes), Y_LF(i,activeNotes));

    % Compare energy over the previous 40 ms
    lookback = 4;

    previousEnergy = Y_LF(max(1,i-lookback),:);
    currentEnergy = Y_LF(i,:);

    % Relative decrease in energy
    relativeDecay = max(0, previousEnergy-currentEnergy) ...
        ./ (previousEnergy + eps);  % eps is to prevent dividing by zero

    % Detect rapid energy decrease
    isRapidDecay = relativeDecay > 0.502;  % can adjust the value

    % Helps deactivate notes that gradually become silent
    isSilent = currentEnergy < 0.00001 * peakEnergy;

    isWeak = isRapidDecay | isSilent;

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
    d.H        = round(fs/100);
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