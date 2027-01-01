# Mac CI timing trial

Denver approved the branch and CI runs in comms 4995. The Mac gate must still run every test, fail on a real error and retain its results. Keep the 70-minute job limit. Leave local parallelism, app targets and release builds alone.

1. Check the five-worker failure in the result bundle from run 53166799766. Keep both real process tests and verify the wait limits independently of scheduling delays.
2. Measure four workers and seed Xcode's compilation cache. Only compiler-managed entries may travel between runs. Keep the project generation, compilation and test steps on every run.
3. Use per-test timings to pick the expensive source scans. Keep detection and fixture coverage, compare the same tests before and after, and check that deliberate violations still fail.
4. Measure five workers and the warm cache. Compare build, running tests, cache overhead and job duration separately from queue time. Keep only measured improvements.
5. Run the local gates, check CI and request independent review. Report the results before any merge decision.
