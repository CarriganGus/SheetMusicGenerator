function results = evaluate_offsets(estNotes, refNotes, matchPairs)

% We only check offsets for notes that already matched.
% The detected note has to end within 50 ms or 20% of the
% reference note's duration, whichever is larger.


% Check if the matched notes end within the allowed time.
est = estNotes(matchPairs(:,1),:);
ref = refNotes(matchPairs(:,2),:);


offsetErr = est(:,2) - ref(:,2);
duration = ref(:,2) - ref(:,1);
offsetTol = max(0.05, 0.20 * duration);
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