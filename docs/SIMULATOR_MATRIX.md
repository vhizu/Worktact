# Paired simulator checks

The iPhone workflow runs macOS, Xcode 26.3 and iOS 26 on two simulator sizes. Worktact retains every test, keyboard check, appearance and required screenshot. Parallel clones on the same host have repeatedly timed out waiting for accessibility snapshots. Each host now runs a single simulator at a time. The device job produces an independently verified unsigned IPA.

## One candidate

An ordinary commit or a local invocation runs all tests for each configured size. A candidate whose subject ends in ` [matrix]` requests a ten-run batch. GitHub Actions assigns the job by workflow run number modulo ten. A single green run is only part of the required evidence.

1. Push the reviewed candidate on main. Confirm the GitHub SHA. The push accounts for the first group.
2. Dispatch the iPhone workflow nine more times on the same main revision using `gh workflow run ios.yml --ref main`. Keep main fixed. Record the ten run IDs and actual group names. A rerun retains its number. Do not count duplicate groups.
3. Inspect all jobs. Use `python3 -I -B scripts/verify-matrix.py RUN1 RUN2 RUN3 RUN4 RUN5 RUN6 RUN7 RUN8 RUN9 RUN10` with an authenticated read-only GitHub CLI and a clean checkout of that exact SHA. Use numeric run IDs. The tool must succeed. Missing evidence, expired artifacts and partial results block acceptance.
4. Check each artifact outside the repository. Require two complete image sets and independent technical and visual review before accepting the candidate. Record the build number and digest separately for each IPA.

| Remainder | Group | UI on each size | PNG on each size |
| --- | --- | ---: | ---: |
| 0 | settings | 2 | 14 |
| 1 | fixed | 1 | 12 |
| 2 | settlement | 1 | 15 |
| 3 | mixed | 2 | 19 |
| 4 | future | 2 | 8 |
| 5 | production | 3 | 19 |
| 6 | journal | 1 | 27 |
| 7 | foundation | 12 | 68 |
| 8 | fields | 4 | 19 |
| 9 | rates | 3 | 23 |

Use this order for the candidate with the separate settings group. Earlier runs through 159 use the plan from their own revision. Settings now has independent keyboard and scrolling checks for free text and previews. Keep all ten groups mandatory. Read the assignment table from the tested commit when interpreting historical runs.

Run 76 on SE finished the payment calendar and future rule scenarios, then reached the 85-minute limit during the production scenario. The three now have separate assignments. The fixed-rate editor and the long journal journey also run separately. The mixed group checks conflicting premiums and entry transfer.

After runs 136–144, three complete classes moved with their images to shorter assignments. Rates includes the unavailable forecast in Russian and English and inventory search. Production includes the choice and required photo scenario. The foundation, mixed and fields groups had previously exceeded 50 minutes of UI work alone on SE. Compare the simulator build start and finish markers separately from simulator readiness, tests and evidence collection.

The median time between the start of the simulator build and the UI group marker was 22.6 minutes on the 17 jobs with both markers in runs 136–144. With whole-module compilation forced on clean Debug builds in 145–147, it was 25.8 minutes in six jobs. The interval also includes simulator readiness. The samples came from different hosts and revisions. There was no clear gain, so use Xcode's default Debug compilation mode again. Keep the separate build finish marker and all tests, coverage and evidence requirements.

In run 107, SE reported all three mixed tests passed before the 85-minute job deadline interrupted Xcode and prevented evidence collection. The deadline remains 85 minutes. A cancellation is incomplete even if every test has logged success. Require every assertion, in-test wait, simulator configuration and attachment on the same candidate. Track build, test and evidence export times separately when diagnosing cancellations.

Each Pro group also runs all ordinary and integration methods. These overlap and are counted once for the full batch. Require 651 distinct ordinary methods, all 31 UI methods on each size, zero skips and all 224 named images per size. The foundation group also verifies the dark appearance immediately after selection and after a cold launch, navigation titles, the week start override in both languages and the warning before exporting a full backup. Pro uses the light appearance and SE uses the dark appearance at accessibility-large. If more tests or views are added, update the partition checks and this count together.

The future group also covers the About screen in both languages. Verify the version, build, optional feedback preview and sharing control without opening sharing services. Confirm that the four-line preview contains only the displayed version, build, selected area and topic. The feedback channel remains a pre-release decision.
Repeat with the longest choices. Reset each picker separately and require the preview and sharing control to disappear.

In the settings group, verify the separate text editor in both languages. The reviewed text is the only input to its sharing action. Require the empty hint, whitespace warning, keyboard, confirmation on close, retained edits, deletion, empty reopen and version history. Use the synthetic test message only. Keep the share sheet closed during automation.

Check the language and accessibility page with the system weekday and after an explicit Wednesday override. Confirm the theme and accent in the appearance preview. Move Breaks before Shift progress and verify this order in the card preview. Check persistence after relaunch before resetting and verify the default order after a second relaunch. Validate the regional and order images on both sizes.

Require the short free-text message and its sharing action in the same frame. For a synthetic 48-line message, collect separate frames of the beginning, the last line and the entire action in both languages. Return without transmission and verify the exact message in the editor before discarding it.

The fields group also checks custom date order, hour cycle and measurement units on both languages, including persistence after relaunch and restoration of the system defaults. Verify that language, week start and financial values remain unchanged.

The mixed group checks the Workspace title after a transfer. Require a stable navigation background while the primary action scrolls behind the title. Check the same-row title contrast on both sanitized wsTransferred images and inspect the result visually.

The program in `scripts/ui-plan.py` maps every class and every expected screenshot to exactly one group. `scripts/test-summary-check.py` and `scripts/evidence-check.py` exercise positive and negative synthetic manifests. Any recorded assertion failure remains a failure. The single retry for a simulator accessibility initialization failure repeats the entire assigned set.
