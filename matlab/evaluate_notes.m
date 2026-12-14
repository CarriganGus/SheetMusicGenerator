function results = evaluate_notes(estNotes, refNotes, tolSec, verbose)

% A note counts as a match if it starts within the time tolerance
% and has the same MIDI pitch.
% Each row is [onset time (s), offset time (s), MIDI pitch].

if nargin < 3 || isempty(tolSec)
    tolSec = 0.05;
end
if nargin < 4
    verbose = true;
end
numDet = size(estNotes, 1);
numRef = size(refNotes, 1);

%% Greedy one-to-one matching
onsetErr = estNotes(:,1) - refNotes(:,1).';
pitchHit = estNotes(:,3) == refNotes(:,3).';
candIdx  = find(abs(onsetErr) <= tolSec & pitchHit);
[~, sortOrd] = sort(abs(onsetErr(candIdx)));
candIdx = candIdx(sortOrd);

detUsed = false(numDet, 1);
refUsed = false(numRef, 1);
matchPairs = zeros(0, 2);
for c = 1:numel(candIdx)
    [dIdx, rIdx] = ind2sub(size(onsetErr), candIdx(c));
    if ~detUsed(dIdx) && ~refUsed(rIdx)
        matchPairs(end+1, :) = [dIdx, rIdx]; %#ok<AGROW>
        detUsed(dIdx) = true;
        refUsed(rIdx) = true;
    end
end
matchPairs = sortrows(matchPairs, 2);

%% Metrics
numTP = size(matchPairs, 1);
numFP = numDet - numTP;
numFN = numRef - numTP;
precVal = numTP / max(numDet, 1);
recVal  = numTP / max(numRef, 1);
if precVal + recVal > 0
    f1Val = 2*precVal*recVal / (precVal + recVal);
else
    f1Val = 0;
end

results = struct('numDet', numDet, 'numRef', numRef, ...
    'TP', numTP, 'FP', numFP, 'FN', numFN, ...
    'precision', precVal, 'recall', recVal, 'f1', f1Val, ...
    'matchPairs', matchPairs, 'falsePosIdx', find(~detUsed), ...
    'missedRefIdx', find(~refUsed), 'tolSec', tolSec);

if verbose
    fprintf('Notes:  %d detected, %d reference | TP %d  FP %d  FN %d\n', ...
        numDet, numRef, numTP, numFP, numFN);
    fprintf('P = %.3f  R = %.3f  F1 = %.3f (onset +/-%.0f ms, exact pitch)\n', ...
        precVal, recVal, f1Val, 1000*tolSec);
end
end
