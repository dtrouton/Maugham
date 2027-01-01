# Mac CI timing trial

Denver approved the branch and CI runs in comms 4995. The Mac gate must still run every test, fail on a real error and retain its results. Keep the 70-minute job limit. Leave local parallelism, app targets and release builds alone.

1. Check the five-worker failure in the result bundle from run 53166799766. Keep both real process tests and verify the wait limits independently of scheduling delays.
2. Measure four workers and seed Xcode's compilation cache. Only compiler-managed entries may travel between runs. Keep the project generation, compilation and test steps on every run.
3. Use per-test timings to pick the expensive source scans. Keep detection and fixture coverage, compare the same tests before and after, and check that deliberate violations still fail.
4. Measure five workers and the warm cache. Compare build, running tests, cache overhead and job duration separately from queue time. Keep only measured improvements.
5. Run the local gates, check CI and request independent review. Report the results before any merge decision.

## Measurements before restoring the compiler cache

Times exclude waiting for a hosted runner. XCTest reports elapsed testing time separately from the build. The job includes setup and reporting. Each row is one observation.

| Run | Workers | Mac job | XCTest | What happened |
| --- | ---: | ---: | ---: | --- |
| [Main](https://github.com/dtrouton/Maugham/actions/runs/53166463090) | 2 | 44m07s | 32m39s | Passed |
| [Earlier trial](https://github.com/dtrouton/Maugham/actions/runs/53166799766) | 5 | 31m38s | 18m40s | Helper elapsed-time check failed |
| [First trial](https://github.com/dtrouton/Maugham/actions/runs/53188118574) | 4 | 35m01s | 21m21s | A generated paragraph ID occurred twice. Xcode restarted the worker. No compiler cache was saved. |
| [Second trial](https://github.com/dtrouton/Maugham/actions/runs/53195820262) | 5 | 33m02s | 19m27s | The figure paint ratio failed and a DOCX test timed out. The compiler cache saved in 19s. |

The next trial returns to four workers with the restored snapshot. The fifth worker saved about two minutes in XCTest in the second trial. Both five-worker runs had timing failures. Keep the timeout and the full scheme.

Locally, selecting UpdateSwapHelperEndToEndTests and TripwireGrepTests took 186.85s before and 89.92s after. The same 305 source checks accounted for 183.56s and 87.43s of summed case time. They run alongside other suites, so the local difference cannot be subtracted from the total CI duration. The helper gained a deadline test. The generated RestorePairs fixtures now retry repeated IDs while retaining identical and near-identical paragraphs, with a separate forced collision check.
