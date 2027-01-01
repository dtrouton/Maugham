# Mac CI timing trial

Denver approved the branch and CI runs in comms 4995. The Mac gate must still run every test, fail on a real error and retain its results. Keep the 70-minute job limit. Leave local parallelism, app targets and release builds alone.

1. Check the five-worker failure in the result bundle from run 53166799766. Keep both real process tests and verify the wait limits independently of scheduling delays.
2. Measure four workers and seed Xcode's compilation cache. Only compiler-managed entries may travel between runs. Keep the project generation, compilation and test steps on every run.
3. Use per-test timings to pick the expensive source scans. Keep detection and fixture coverage, compare the same tests before and after, and check that deliberate violations still fail.
4. Measure five workers and the warm cache. Compare build, running tests, cache overhead and job duration separately from queue time. Keep only measured improvements.
5. Run the local gates, check CI and request independent review. Report the results before any merge decision.

## Timing evidence

Times exclude waiting for a hosted runner. XCTest reports elapsed testing time separately from the build. The job includes setup and reporting. Each row is one observation.

| Run | Workers | Mac job | XCTest | What happened |
| --- | ---: | ---: | ---: | --- |
| [Main](https://github.com/dtrouton/Maugham/actions/runs/53166463090) | 2 | 44m07s | 32m39s | Passed |
| [Earlier trial](https://github.com/dtrouton/Maugham/actions/runs/53166799766) | 5 | 31m38s | 18m40s | Helper elapsed-time check failed |
| [First trial](https://github.com/dtrouton/Maugham/actions/runs/53188118574) | 4 | 35m01s | 21m21s | A generated paragraph ID occurred twice. Xcode restarted the worker. No compiler cache was saved. |
| [Second trial](https://github.com/dtrouton/Maugham/actions/runs/53195820262) | 5 | 33m02s | 19m27s | The figure paint ratio failed and a DOCX test timed out. The compiler cache saved in 19s. |
| [Warm trial](https://github.com/dtrouton/Maugham/actions/runs/53199995203) | 4 | 28m57s | 20m35s | The Escape-key and admission tests failed. This run preceded the chart fix. |

The fifth worker saved about two minutes in XCTest in the second trial. Both five-worker runs had timing failures. Keep the timeout and the full scheme.

Locally, selecting UpdateSwapHelperEndToEndTests and TripwireGrepTests took 186.85s before and 89.92s after. The same 305 source checks accounted for 183.56s and 87.43s of summed case time. They run alongside other suites, so the local difference cannot be subtracted from the total CI duration. The helper gained a deadline test. The generated RestorePairs fixtures now retry repeated IDs while retaining identical and near-identical paragraphs, with a separate forced collision check.

## Why keep the cache and change the DOCX fixture

The four-worker cold and warm builds took 11m09s and 6m06s from the start of the xcodebuild step to CompilationCacheMetrics. The warm run recovered 263 of 311 cacheable tasks after a 15s restore of 366 MiB. The five-worker cold build took 10m57s with 0 of 326 hits and seeded that snapshot. Runner speeds vary. The warm run also had source changes, so these observations give an estimate of the benefit. A weekly key allows a new snapshot and the workflow uploads the report before the time-limited save.

The DOCX compiler suite generated 14 chart images of 192 × 96 pixels. For each pixel AppKit reported three colour errors, with the Xcode session log recording the output twice. The 16 cases took 16.34s locally with a 151 MB session log. Setting explicit RGB samples took 2.69s with an 82 KB log and no colour errors. The JPEG test checks both halves of the decoded PNG. The full local Mac scheme passed with the change, including all 16 DOCX cases in 3.98s of combined case time. The separate property-test budget has varied between passes and failures and remains unchanged.
