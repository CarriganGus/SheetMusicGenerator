function results = evaluate_offsets(estNotes, refNotes, matchPairs)

% Extract matched notes
est = estNotes(matchPairs(:,1),:);
ref = refNotes(matchPairs(:,2),:);

% Calculate offset errors
offsetErr = est(:,2) - ref(:,2);

% Calculate reference durations
duration = ref(:,2) - ref(:,1);

% Offset tolerance
offsetTol = max(0.05, 0.20 * duration);

% Determine correct offsets
offsetHit = abs(offsetErr) <= offsetTol;

% Calculate metrics
results.accuracy = mean(offsetHit);
results.meanErr = mean(offsetErr);
results.meanAbsErr = mean(abs(offsetErr));
results.maxAbsErr = max(abs(offsetErr));
results.offsetErr = offsetErr;
results.numCorrect = sum(offsetHit);
results.numMatched = size(matchPairs,1);

% Print results
fprintf('Offsets: %d matched | Correct %d  Incorrect %d\n', ...
    results.numMatched, results.numCorrect, ...
    results.numMatched - results.numCorrect);

fprintf('Accuracy = %.3f | mean err %.1f ms, mean |err| %.1f ms, max |err| %.0f ms\n', ...
    results.accuracy, 1000*results.meanErr, ...
    1000*results.meanAbsErr, 1000*results.maxAbsErr);