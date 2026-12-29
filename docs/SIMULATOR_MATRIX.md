# Paired simulator checks

The iPhone workflow runs macOS, Xcode 26.3 and iOS 26 on two simulator sizes. Worktact retains every test, keyboard check, appearance and required screenshot. Parallel clones on the same host have repeatedly timed out waiting for accessibility snapshots. Each host now runs a single simulator at a time. The device job produces an independently verified unsigned IPA.

## One candidate

An ordinary commit or a local invocation runs all tests for each configured size. A candidate whose subject ends in ` [matrix]` requests a five-run batch. GitHub Actions assigns the job by workflow run number modulo five. A single green run is only part of the required evidence.

1. Push the reviewed candidate on main. Confirm the GitHub SHA. The push accounts for the first group.
2. Dispatch the iPhone workflow four more times on the same main revision using `gh workflow run ios.yml --ref main`. Keep main fixed. Record the five run IDs and actual group names. A rerun retains its number. Do not count duplicate groups.
3. Inspect all jobs. Use `python3 -I -B scripts/verify-matrix.py RUN1 RUN2 RUN3 RUN4 RUN5` with an authenticated read-only GitHub CLI and a clean checkout of that exact SHA. Use numeric run IDs. The tool must succeed. Missing evidence, expired artifacts and partial results block acceptance.
4. Check each artifact outside the repository. Require two complete image sets and independent technical and visual review before accepting the candidate. Record the build number and digest separately for each IPA.

| Remainder | Group | UI on each size | PNG on each size |
| --- | --- | ---: | ---: |
| 0 | foundation | 11 | 56 |
| 1 | settlement | 3 | 25 |
| 2 | rates | 3 | 35 |
| 3 | journal | 3 | 35 |
| 4 | fields | 4 | 19 |

Each Pro group also runs all ordinary and integration methods. These overlap and are counted once for the full batch. Require 578 distinct ordinary methods, all 24 UI methods on each size, zero skips and all 170 named images per size. The foundation group also verifies navigation titles, the warning before exporting a full backup and the unavailable net forecast in Russian and English. Pro uses the light appearance and SE uses the dark appearance at accessibility-large. If more tests or views are added, update the partition checks and this count together.

The program in `scripts/ui-plan.py` maps every class and every expected screenshot to exactly one group. `scripts/test-summary-check.py` and `scripts/evidence-check.py` exercise positive and negative synthetic manifests. Any recorded assertion failure remains a failure. The single retry for a simulator accessibility initialization failure repeats the entire assigned set.
