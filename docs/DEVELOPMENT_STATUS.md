# Development checkpoint

Foundation PASS at 32cf74b. Core PASS at d61fa67. Initial privacy controls at 51f90a7.

## Calendar and regional preferences, backup and Workspace regression

- T8-01. On 5bd9d56 the cleanup path misclassified an extended future envelope inside either supported framed format as a damaged daily backup. Inspect the independent inner schema before replacing a recent copy or pruning a batch. Validate a replacement and read it back before removing the damaged file. Preserve unknown formats. Test truncation, stale reads, added fields and transport damage.
- Add optional week order and regional formats to the configuration in migration 9. Export the original foundation schema for system defaults and schema 2 for explicit overrides. Restore all profiles with their settings. Keep shifts, currencies, payroll boundaries and form units unchanged.
- In More, preview the theme and card order without records. Reset appearance separately from visibility and ordering. Verify the language, accessibility status, optional weekday, date order, hour cycle and units in both languages and after restart.
- Keep the four-line feedback and free-text editor separate. Show the exact text before sharing. No message is sent automatically. Check close confirmation, memory-only drafts, privacy in the background and returning from the review screen.
- Runs 151 and 152 passed both simulator jobs on ec5d096. Keyboard input worked. Some financial comparisons and totals were clipped in the images. Recheck the complete strings and their labels in fixed and mixed. UX8-01 reproduced on Pro while scrolling the new entry action under the Workspace title. Require a stable title foreground and background on both sizes.
- Preserve F145, F149 and the Today timestamp check as open until the relevant simulator runs pass on one revision. Run the complete [paired simulator matrix](SIMULATOR_MATRIX.md), including a separate settings group. Finance and Workspace require independent technical and visual acceptance before dependent integration.

## Relaunch investigation on ec5d096

- Run 149 passed the future policy scenario on SE. On Pro, 625 tests passed and the UI scenario failed inside the second relaunch at ModuleScenarios.swift line 53. Neither of the two screenshots establishes that the final history checks ran. The underlying cause is unresolved.
- Run 150 passed production on both sizes with 628 tests on Pro, three on SE and 19 images each. These results apply only to ec5d096.
- Use the primary text color for the valuation time on Today after review of the light appearance in run 150. Check the timestamp alongside both totals when visible and restored, and its absence when hidden and after restart. Recheck the production images on both sizes.
- Trace synchronous launch and termination separately from the state waits. Report only fixed failure categories. Preserve the same store, waits, assertions and runner retry policy. Require the full paired matrix on the candidate, including the About scenario in the future group.

## Native evidence on b0d851a

- Run 146 passed all three jobs. The simulators returned 623 of 623 tests on Pro and 3 of 3 on SE, with 23 screenshots per size. Both verified the overnight calculation, the unavailable forecast in two languages and the second item with a matching name after restart. Recheck the currency label on SE.
- Run 147 passed the entire journal journey on SE, including the exact Q52 value on the migration sheet and the repeat checklist. All 27 screenshots were collected. Pro reached the repeat checklist after the export checks but timed out without a final summary or pictures. This leaves Workspace open. Require the complete journal group on both sizes.
- Revert the simulator compilation override after [timing the clean builds](SIMULATOR_MATRIX.md). Keep the existing timeout and checks. The next candidate still needs the whole matrix, including the native report cancellation and the long feedback choices.

## Settings and optional feedback

- About displays verified version and build numbers, test release notes and an optional feedback preview in both languages. Only the two checked numbers and two explicit choices appear in the preview. A person chooses whether and where to share it. There is no default recipient, work data, diagnostic attachment or automatic transmission. Decide the public support channel before release.
- AQ-01, AUX-01 and AUX-02. Check both bundle values and the exact four lines. Measure the navigation bar instead of assuming a fixed header. Repeat with long choices and reset each field independently. Confirm that sharing is unavailable after either reset.
- Extend the future group to include the two languages. Require 627 distinct ordinary methods on Pro and 27 UI methods with 206 named screenshots per size on one revision. Verify native sharing and cancellation on an authorized test device without sending a message.

## Native export follow-up to 145

- UX6-01. On b0d851a the SE and Pro tab bars remain readable over the gross amount in actual and forecast views.
- UX6-02. On SE the new forecast in 145 and the currency of the unpaid-break total in 146 were clipped. Extend the four full-row checks on ec5d096 to twelve more results including the unpaid break, comparison and production inputs. Keep all amounts and subsequent assertions.
- UX6-03. The heading can scroll out of sight when comparing versions. State which rules produced the original take-home amount in the row itself. Verify the spoken labels alongside 1,050.00 RUB under the original rules and 125.00 RUB under the edited rules.
- F145. Both sizes reached CSV and reported an ambiguous command before the sheet gesture. This diagnostic also covered an unstable frame or a navigation bar with no default tap point. Keep the native picker, require exactly one Save command and its own bar, and never activate Save. Look for an explicit cancellation command on that bar. For an icon-only sheet, reserve a continuous drag in the widest visible gap clear of all buttons. Reject invalid frames or changing ownership. Log fixed labels and source lines only.
- Require proof that CSV and PDF dismiss, the export command works again and the same four history events remain. A local gesture simulation cannot close this finding. Use the [paired simulator checks](SIMULATOR_MATRIX.md) on one revision.

## Recovery of temporary copies

- Interrupted CSV exports, archive buffers and restore previews can outlive their owner if the process stops before cleanup. On first use of the private temporary container, check only recognized draft directories with canonical identifiers and known entries. Leave symbolic links, unexpected contents, ordinary UUID names, user archives and live picker copies alone. Old anonymous temporary files cannot safely be attributed to the app. The system remains responsible for those.
- Tests cover interrupted copies including SQLite companions and attachments, mixed folders, links, isolation and active files across repository opens. Also exercise a cold launch after terminating with a synthetic CSV picker open. Check actual file protection on iPhone when signing is available.
- UX6-02 requires full result rows in the hourly, overnight, future forecast and withdrawal images. T6-01 gives a nonempty sample field its own fixed diagnostic without publishing a value. Require the updated [simulator matrix](SIMULATOR_MATRIX.md), both sizes and independent review. No acceptance is inferred from local checks.

## Follow-up to runs 136–144 on 9fb880d

- Finance and Workspace remain open. Only fields and future completed on both sizes with a device package. Five simulator jobs were cancelled. See the [updated assignments](SIMULATOR_MATRIX.md) for the next full regression.
- UX6-01. The inverted gross card behind the SE tab bar washed out its icons and labels. Use the themed surface with the large figure and a hard lower scroll edge. Reinspect financeRestoredActual and financeRestoredForecast on both sizes.
- F136. Both sizes presented the CSV picker and failed to dismiss it. Pull the verified sheet bar through most of the remaining height when there is no named cancel action. Require dismissal of both CSV and PDF before checking history.
- W138. The compact journal passed checklist completion but could not reveal the old value in the migration sheet. Use the sheet bounds and check the exact retained text.
- F142. Pro did not show a keyboard for the piece quantity. Position the complete empty sample editor before entering the quantity and require the keyboard and all money checks again.

## Checklist evidence after run 111

- Compact on d23653d reached the first manual checklist, then failed the switch-state assertion. The two images show identical content with the control partially covered by the sheet toolbar. Reframe the entire switch after checking the disabled completion action. Require the real switch to change state in one tap, verify the enabled action, save the completed run, reopen it and verify a separate unchecked run. Keep the existing assertions and evidence requirements.
- A rejected backup preview now reports its own status separately from maintenance or listing errors. Test a checksum-valid archive with an explicit policy for a missing owner, then verify recovery through both direct preview and refresh.

## Backup integrity and compact evidence after 8c8f5c3

- ROT-03 preserves newer JSON versions with unfamiliar fields as well as unrecognized framed versions. The fallback version check cannot admit a document for import. A local copy rejected during full preview remains flagged for this session until a fresh preview succeeds or the copy is no longer present. Rechecking never applies the archive.

- ROT-01 was reproduced with a truncated automatic backup and corruption of the same length. For a recent daily copy, validate the current archive envelope and digest before accepting its date. Cache only in memory for the matching identifier, creation time, size and modification time. Reading that copy resets the cache. Before removing a damaged generation, validate a fresh export in the disposable database and verify the staged write byte for byte. Keep protection and manual exports separate. An unreadable file, an unsupported version or a failed repair leaves the originals in place. Excess generations still require the existing full cleanup check.
- Reserve a distinct temporary name for unpublished local backups. On the next maintenance or write, discard only regular files in this namespace. Leave other names and directories untouched. A synthetic two-profile restore with shifts, a break, receipts, versioned forms and photos was interrupted at twelve points in each of two SQLite journal modes. Local checks on the Windows adapter verified 24 restarts and retries. Native file protection and iOS interruption checks remain open.
- V108SE-B1 surfaces the backup warning in Settings, hides an unavailable list and shows progress while retrying. A blank profile reports why Save is unavailable in the exit sheet. For V108SE-E1, capture the first interval after removing the second, and require the full enabled confirmation action in both schedule reviews. Keep all previous evidence.
- Run 108 Compact on d23653d passed all twelve UI methods and returned 62 images. Both localized forecast screens were present. Its Pro counterpart failed. Runs 127–135 target 8c8f5c3. On the next candidate require 620 ordinary methods, 26 UI methods and all 200 images on each size, with zero skips. Verify privacy, the fresh matrix, VoiceOver, backup failures, large files and both independent reviews before sign-off.

## Follow-up to simulator runs 108 and 109

- Run 108 Pro on d23653d finished the Russian forecast and then failed to find the English tab. Use separate launch proxies and verify the shell and localized tab independently. Require both forecasts and both images.
- Run 109 Pro on d23653d reached the CSV picker but found no matching cancel action. Check the native sheet dismissal gesture only on a unique navigation bar with the known Save command when a named cancel action is absent. Never press Save, use arbitrary coordinates, read document names or capture picker images. Verify dismissal, the active export menu, no error and unchanged history after CSV and PDF.
- The comparison uses one field per shared unit. Only the original disclosure includes inputs exclusive to previous rules. Check 125 and 1050 separately, then return to 125. Distinguish custom conditions and their historical captions from built-in overtime even when the names match.
- For an unavailable start reminder the shift remains saved. A one-time notice explains missed alerts. Only a separate recoverable scheduling failure calls for a retry.

## Independent local review of pay rules and reminders

- Local review reproduced and rechecked F5-NEG-01, FLOW-01 through FLOW-05 and RG-01. The original example may explain which deduction fails without blocking the corrected proposal. Recheck the proposed version and the original on both simulators.
- RG-02. With two overlapping shifts in one profile, retain an existing request when a live start coincides with a scheduled checklist. Compare a shared whole-second slot, a fractional start with a separate target, and a stale system request. Check independent form alerts and re-open each action.
- RG-03. Compare 60 and 61 distinct start actions with overlapping rules. A one-time warning should explain lost actions without implying the shift failed or that a retry will send elapsed reminders.
- Simulator regression remains open. Run 107 on SE logged all three mixed UI scenarios as passed, then timed out before evidence upload. Require the complete matrix on a single candidate and independent review of the resulting screens.

## Independent review on 14df73f

- F5-NEG-01. Review a day with a fixed deduction followed by a percentage of the remaining balance. Check a day without hours, diagnostic lines, report completeness, strict calculation, a rejected replacement and an explicit historical repair after restart.
- FLOW-01 through FLOW-04. Test identical premium names with different values and priorities, two matching hourly source names, the percentage and its basis in the calculation, and manual units for split shifts. In the form editor verify a second identical field by its position. Rename it without saving, cancel removal and then confirm removal of just the original field.
- RG-01. Verify an immediate workspace task on a new live manual start at whole and fractional seconds. Check a repeated command, reopening, revoked permissions, inactive profiles and unrelated future requests. Verify real notification delivery separately.
- Check profile announcements through the monthly statistics links and the confirmation for cancelling a future schedule version.

## Independent review on d23653d

- F5-ADJ-01. Two individually valid adjustments could make a period unreadable even after a balancing entry. Check exact historical totals, restoration, actual hours, negative corrections, the neighboring period and rollback. See [settlement policy](ARITHMETIC.md).
- V5-04. Quick entries now use the explicit shift owner from the selector. Check the two numbered targets separately with large text and VoiceOver. The profile picker and history use the profile list order, which is separate from the shift order.
- S76-05. Check that the payment note, date and amount allocated to the selected period are visible above the tab bar. Keep both report cancellation checks.
- Finance and Workspace need the complete native matrix and independent confirmation of the fixes.

## Simulator review on 07059b7

- In run 99 the exit action height check failed on Pro. On SE the test could not reach the remaining interval after removing the second one. Check the final hit areas, cancellation, the retained hours and adding a second interval again.
- Run 100 reached the system report picker but could not identify a reachable cancel button. Verify both file types separately, including the restored balance explanation and unchanged history. Never capture the system picker.
- Run 103 on SE passed photo validation and reordering. Inspect the full clear action at large text sizes. On run 107 the Pro transfer flow timed out reading the list after relaunch. Require the selected tab, title, actual journal action and full transfer workflow.
- Check the selected tab over inverse cards, the warning above timestamps when closing a shift with a break in progress and all exit actions in both appearances.

## Journal links, review and form accessibility

- Run 68 on Pro reproduced the keyboard overlap and missing cancellation in the older journal flow. Review both outcomes on the same new revision, including the full numeric field, its precision warning and the keyboard toolbar.
- A skipped shift remains available for its original record and filters. It cannot start a new entry. Review a missing historical label from the current shift list without replacing the open draft. Require an explicit choice followed by a separate check of the record and its links at save time.
- Switching profiles and returning during a review invalidates that review. Tests cover returning to the same editor, reading a historical checklist run and applying a shift filter. A transaction already submitted must still report its outcome.
- Check the full shift interval, title, inventory code and version contrast. Repeated field titles include their positions in the entry, preview and transfer screens. The stored labels and field IDs stay unchanged. Check VoiceOver with hints disabled and verify the clear actions against two identically named fields.
- Through b7b3029, the local independent retest passed 44 review scenarios on five runs and 41 further interruption checks. Separate UI source review closed the reported selection error and field naming defects. Native review of both sizes and VoiceOver is still required.
- On SE, run 68 captured the empty journal description and equipment result behind the tab bar. Require both inside the viewport. Check the object name before and after keyboard layout, plus mandatory and completion switches before and after activation. Run 68 reached the completion switch before the failure.
- In run 69 on Pro, the required switch for the date field did not report the expected state. Verify the selected field kind, the accessible switch label and its transition from off to on after one tap. Keep both images. The earlier flag and choice flow still failed on this revision.
- For Finance and Workspace require [all nine groups](SIMULATOR_MATRIX.md) on one revision, 604 ordinary methods, all 26 UI tests and 195 images per size. Both gates remain open. The counts below describe earlier revisions.

## Pay exports, effective dates and pending reminders

- Scope file requests to a current payroll read and keep the system presenter stable during list updates. Preserve disjoint civil intervals, wide balances and forecast availability in the output. Exercise cancellation of both file formats.
- Runs 66 and 67 exposed navigation and field sizing failures. Link setup to the rule editor, return from the forecast to the effective date, and invalidate consent on any changed instant including a repeated local time. Check the editable target itself, the overnight example and keyboard clearance on both sizes.
- Name the affected Today card in VoiceOver movement actions. Confirm the requested date focus with VoiceOver on iPhone.
- Keep valid reminders until their scheduled second and match overlapping completions by rule identity. Check real system delivery separately.
- Local review through 8db65ed covers synthetic inputs and source changes. Run 65 passed the foundation group on an earlier revision. Finance and Workspace remain open pending the complete [paired matrix](SIMULATOR_MATRIX.md) and independent review of the same revision. Require 574 ordinary methods, 24 UI methods on each size and 168 images per size.

## Workspace field choices

[Run 64](https://github.com/vhizu/Worktact/actions/runs/52393116329) on SE passed archive and wall clock including the UTC offset. Both choice scenarios stopped before showing the initial options. The issue was not isolated to a specific accessibility attribute.

- C64-01 and C64-02. Use an explicit selection button with separate name and value, and a scrollable list with the current option marked. Check cancellation, field UUID, untouched default, option ownership and the saved choice. Repeat after reordering, trial input and publication.
- P63-01. On [Pro 63](https://github.com/vhizu/Worktact/actions/runs/52391550167), cancellation was absent from the export popover. Verify both alert buttons, cancellation and retained filter. Both sizes still require a new keyboard clearance check.
- Require all 563 ordinary tests, 24 UI methods and 166 images per size via the [paired matrix](SIMULATOR_MATRIX.md).

## Today privacy

Keep Earnings enabled with the settled production example. On both sizes check 15 RUB gross and 13.5 RUB net, hide the card, reopen the same container, and restore the card. No amount or heading may remain on Today while hidden. Earnings must still show 15 RUB after restart. The three payment events must be unchanged. Require 563 ordinary tests, 24 UI methods and 164 images per size in the [paired matrix](SIMULATOR_MATRIX.md).

## Full backup disclosure

The database export includes pay and journal history and photo attachments even when a module is hidden. The previous description listed only Core data. Require the unencrypted-file warning, complete scope, explicit choice and cancellation before invoking the exporter. Verify both languages and both screen sizes. At e21cc8e the [paired matrix](SIMULATOR_MATRIX.md) required 563 ordinary methods, 24 UI methods and 160 images per size.

## Follow-up to 9ffafa4

[Run 62](https://github.com/vhizu/Worktact/actions/runs/52390985705) on 0a7e3b8 passed the 563 ordinary tests on Pro. All three UI tests failed. The target height problem also affected SE. The Pro order guidance was visibly truncated although its accessibility label was complete.

- P62-01. Check the base and system after reopening Fixed. Verify the complete rounding control, its state transition and the restored mode before changing it.
- P62-02. Verify the entire add action, the presented list and the selected premium. Distinguish an unavailable button, an absent option and an unreachable option.
- P62-03. Inspect both steps of the calculation order at both text sizes and recheck the separate guidance on dates and breaks.
- Require 563 ordinary methods, 23 UI methods and 158 screenshots per size on the [same candidate](SIMULATOR_MATRIX.md).

## Follow-up to 6a69d82

The SE review of [41](https://github.com/vhizu/Worktact/actions/runs/52369722354), [56](https://github.com/vhizu/Worktact/actions/runs/52386101723) and [62](https://github.com/vhizu/Worktact/actions/runs/52390985705) found a clipped deduction action, an ambiguous gross forecast and two failures at the 44 pt height check. The posting amount also failed to appear in two tests. The [58](https://github.com/vhizu/Worktact/actions/runs/52388705266) keyboard covered Weight and part of the precision warning. The Pro export confirmation in [43](https://github.com/vhizu/Worktact/actions/runs/52371260267) lacked a visible cancel action.

- UI-FIN-62. Verify the editable component name itself on both sizes. Check the full add action and unpaid break selection. Compare gross, deductions and net with 10% withheld on actual and projected production. Confirm the restored forecast. Repeat entry, allocation and confirmation of the receipt.
- UI-WS-58. Scroll the numeric answer into view after a focus or validation change. Verify the warning and value above the keyboard, then recheck after correcting the extra digit. Check the required switch and completed state across restart. Cancel CSV export inside the alert and verify the filter and single matching row.
- Require all 563 ordinary methods, all 23 UI methods and 153 screenshots per size in the [paired matrix](SIMULATOR_MATRIX.md). Do not combine results from different commits. Both modules still require independent native acceptance.

## Follow-up to 0a7e3b8

[Run 44](https://github.com/vhizu/Worktact/actions/runs/52373074903) tested 10e517e on SE. Archive, date clearing, saving and time controls progressed. Both menu choices stopped in a shared assertion and the combined date and time test could not locate the offset. The failing states have no screenshots. The causes remain unconfirmed.

- C44-01 and C44-02. Give each menu an explicit accessible value and bind each read to the same field UUID. Verify the empty value, then Q2 or No after one selection. Preserve the choice after reordering and the original default after a trial. Distinguish a disabled option from the wrong menu or value.
- C44-03. Show the offset between date and time. Inspect the offset and its associated controls in the editor and preview. Keep the original visibility bounds. Verify the new images and the original checks on both sizes.
- Require all 563 ordinary methods, 23 UI methods and 146 screenshots per size. Both modules still need native and independent acceptance.

## Follow-up to f187d31

The independent source checks of the localized status, calculation order, period instructions and fixed diagnostics passed. Both stages still require complete native acceptance.

- C43-01. [Run 43](https://github.com/vhizu/Worktact/actions/runs/52371260267) passed the inventory scenario on SE. The signed input failed the value assertion before its first screenshot. Check the exact value after insertion and deletion, and capture the first state before the assertion. Keep precision, keyboard and persistence checks.
- C43-02. The second failure occurred while waiting for the preview close action after field reordering. Reveal the entire preview button, capture before and after a single tap, and distinguish missing and unreachable controls. Verify the response form and the absence of saving actions before entering trial values.
- Require all 563 ordinary methods, 23 UI methods and 141 screenshots per size. See the [paired matrix](SIMULATOR_MATRIX.md).

## Follow-up to e5890cd

Both reviewers accepted the P38 and P41 source changes. Native evidence is still required for each size.

- P41-01. Open two isolated production scenarios without entered quantities, in Russian and English. Check the localized unavailable net forecast, reject numbers and currency, and capture the full row in both appearances across the pair of devices.
- P38-02. Capture both complete paragraphs about calculation order and the payment calendar. Verify the final words. Retain the original rounding screenshot and every subsequent check.
- P38-03. Distinguish disabled controls and failed transitions using fixed, source-defined diagnostics. Synthetic tests reject any accompanying runtime text.
- Require 563 ordinary methods, 23 UI methods and 138 images per size. See the [paired matrix](SIMULATOR_MATRIX.md).

## Follow-up to 208b087

The source checks of P37 and UI-WS-13 passed. Native acceptance remains open.

- P38-01. [Run 38](https://github.com/vhizu/Worktact/actions/runs/52361374197) Pro showed only the last word of the conflict warning. Confirm the date, verify that saving is still blocked, and show the entire warning below the navigation bar.
- P38-02. The deduction guidance was clipped on the older build. Verify the multiline fix in 66a0c86 on both sizes.
- P38-03. The same run stopped when disabling the second premium. Identify the expanded supplement by UUID and check the same switch before and after one tap with the whole row visible. Verify the deduction independently at 567, 630 and 567 RUB. Keep all three assertions for 156, 132 and 156 RUB.
- P41-01. [Run 41](https://github.com/vhizu/Worktact/actions/runs/52369722354) verified all 562 Pro methods including the three settlement cases. Keep unavailable amounts legible at primary contrast and allow full wrapping. Verify both languages, appearances and text sizes.
- Require all 563 ordinary methods, 22 UI methods and 134 images per size on one revision. See the [paired matrix](SIMULATOR_MATRIX.md).

## Follow-up to 348bc57

Both reviewers accepted the C36 and C38 changes in source. Native confirmation remains open.

- P37-01 and P37-02. [Run 37](https://github.com/vhizu/Worktact/actions/runs/52360057505) passed both settlement cases on Pro. Visual review found a clipped cancellation title and single-digit seconds. Shorten the title, retain the confirmation and use two-digit minutes and seconds. Verify the forecast after deductions as well as gross and bring the complete net row into view after restart.
- UI-WS-13. Two Pro form cases stopped on title entry and saving options. Wait for the original field to report the exact text, verify the title after dismissing the keyboard and require disabled save for duplicate Q1 followed by enabled save for Q2. Capture both the template title and corrected choices.
- Require 563 ordinary methods, 22 UI methods and 127 named images per size on one revision. See the [paired matrix](SIMULATOR_MATRIX.md).

## Follow-up to 6d51243

The technical and interface reviewers reproduced the numbered-name collision and accepted the revised selection logic in source. The same 1,000 triples produced 30 collisions before and zero after. Native acceptance of Finance and Workspace remains open.

- C36-01a. Exercise three simultaneous starts with two identical names, a literal numbered name, hidden progress and large type. Check each choice, full action bounds and the identity of the active break through two launches.
- C38-01 and C38-02. [Run 38](https://github.com/vhizu/Worktact/actions/runs/52361374197) SE passed the 4,760 to 4,550 RUB trial and discard. The old picker cropped the rounding mode and the add-break title ended in an ellipsis. Measure the title and selected value together, retain every choice, and check the complete rows at large text sizes.
- C38-03. The other two SE cases stopped locating the base name. Reveal the newly inserted field after explicit selection, replacement or expansion. Check the empty field, keyboard clearance and selected system. Cancel a replacement with an unsaved rounding edit and verify the previous name, amount, unit and draft mode. Reopen, confirm and check the new basis.
- Linked archive regression. Import into empty and populated stores. Reopen two equal-name profiles with distinct closed shifts, night work, unpaid rest, partial allocations, two form versions and synthetic images. Check divergent copies with equal summaries, stale consent, idempotence and safety recovery. The local adapter passed 450 domain and 135 SQLite tests with overlapping coverage. Actual GRDB and image decoding require Apple tests.
- Require the [paired matrix](SIMULATOR_MATRIX.md) for one revision with 563 ordinary methods, 22 UI methods and 125 named images per size, plus independent technical and native visual review.

## Follow-up to 10e517e

Both independent reviewers reproduced a C36-01 collision with a literal numbered profile name. When any two names match, prefix every active shift with its unique position. Check names with a literal prefix and suffix at identical start times after reordering. This checkpoint required 562 ordinary methods, 21 UI methods and 116 named images per size.

## Follow-up to 66a0c86

The technical and source UI reviews of the preceding changes passed within scope. Finance and Workspace still need independent native acceptance.

- C36-01. In the compact evidence from [run 36](https://github.com/vhizu/Worktact/actions/runs/52359124313), the selector could scroll off screen while the preferred profile remained in the header. Show the selected owner on each action during simultaneous work, including the break menu. Match the selector's ordinal for identical names. Check the owner before and after switching profiles and capture the action area.
- C36-02. Both sizes passed nine of ten interface scenarios. The older date editor failed at save after clearing the field. Verify the scoped action from ec0a578 for presence, enabled state and reachability. Capture the cleared date and check the journal title both before and after dismissing the keyboard. Require all subsequent save, reopen and persistence checks.

## Follow-up to ec0a578

The independent technical review passed the production scenario, partial amounts, revised shift labels and the two-step record save. The interface review confirmed the separate editor actions in source. Native evidence is outstanding.

- UI-FIN-08. On [run 34](https://github.com/vhizu/Worktact/actions/runs/52354226548) Pro, 555 of 556 tests passed. Night earnings reached 4,760 RUB, then the break picker could not be reached. Use sibling form rows, scroll to the newly inserted picker and verify its value before and after selection. Check 4,550 RUB after the unpaid break and zero postings after restart.
- UI-FIN-09. Two Pro images truncated the deduction explanation. Check the entire text, values, date contrast and the announced state of the planned rules on both sizes.
- UI-WS-13. Check both edges of the corrected input before dismissal. Filter and journal search now use separate input identifiers. Distinguish removal from a draft from a saved change.
- This checkpoint required 559 ordinary methods, 21 UI methods and 113 named images per size. Finance and Workspace remain open.

## Follow-up to bd5d645

Independent reviews confirmed the payroll boundary checks and the selected filter label after reopening. The following regressions still need both simulator sizes and independent review. Finance and Workspace remain open.

- UI-WS-13. [Run 35](https://github.com/vhizu/Worktact/actions/runs/52356818304) on 13c47f2 passed 558 of 560 Pro checks. The two failures involved saving a nested field and a corrected signed value. Each child now has its own toolbar identifiers. Verify the precision warning above the keyboard, retention of the second answer and the move between two saved versions. Check the field before and after keyboard dismissal.
- [Run 32](https://github.com/vhizu/Worktact/actions/runs/52343614985) reached eight successful Compact cases and two failures before timing out. Recheck focus and clearance in the split shift editor and keyboard dismissal in the clock field editor.
- UI-FIN-07. Exercise the separate production inputs screen on a running shift. Confirm the calculation instant, previously unknown values, separate actual and expected quantities, invalidation of consent, a single posting and restored amounts after relaunch.
- At this checkpoint the matrix required 559 ordinary methods, 21 UI methods per size and 112 images per size. Do not combine revisions. Integration work that depends on these modules is blocked until acceptance.

## Follow-up to c66c32e

Technical checks passed the premium boundary, including the first cent, and reselection from page two of archived and active shift history. UI review found that Save still compared only the filter values. Selecting a new label for the same ID could leave Save disabled. The payroll model is unchanged. UI-WS-12 now compares the selected row at presentation with the one explicitly chosen. Verify both the enabled state and the selected label after reopening. Native tests and independent review remain required.

## Follow-up to 13c47f2

Independent checks passed receipt retry, visible answers and reselection in an already open filter. Two additional cases require recheck.

- UI-FIN-07. A premium that starts after preview requires review even when the threshold was previously unknown, is being removed, or remains unchanged while units change. Check both sides of every amount as well as the difference.
- UI-WS-12. A historical shift pinned in a reopened filter can predate the sheet itself. Only an explicit selection from a verified current page may replace its label. Revalidate the selected shift when applying.
- This checkpoint required 559 ordinary methods, 20 UI methods on each size, and 106 images per size. Both gates remain open pending native evidence and independent review.

## Follow-up to f43ac85

Independent tests passed FIN-12-L, FIN-14-U, FIN-14-W and WS-16. Older archives retained the exact allocated and unallocated totals through two restores. The recheck found four more cases. Verify each against the new revision.

- A posted work interval can be newer than the original receipt draft. Keep the calendar and period pinned while checking the current work revision before retry.
- UI-FIN-07. Recheck the financial effect at commit even if no write occurred. Show actual and forecast comparisons with the valuation time. Continuing accrual requires explicit permission for a changing effect and cannot introduce a new premium or reverse an effect.
- UI-WS-12. An explicit choice of a revised shift from the latest filter page should update its caption without modifying a frozen entry editor.
- UI-WS-08. Ignore visually empty answers in the two-line excerpt without changing the original text. Check keyboard clearance in both nested editors and the shared rounding controls on each simulator.
- This checkpoint required 557 ordinary methods, 20 UI methods on each size, and 106 images per size.


## Candidate after 22c9529

Finance and Workspace remain open. The independent review of 22c9529 passed the original FIN-11 through FIN-15 and WS-11 through WS-15 reproductions. It found further issues in historical totals, rule previews, large histories, drafts, filters and stale reminder links. Recheck all of these on the next paired simulator matrix.

- FIN-12-L. Schema 7 and backup replay accept the exact historical total of multiple valid payments even when it exceeds the limit for a single entry. New payments cannot increase an over-limit balance. The per-entry limit remains 18 whole and eight fractional digits.
- FIN-14-U and FIN-14-W. Schema 8 reconstructs latest input references by period and rule version. A rule preview checks hidden unit assignments before requesting consent. Replacing production figures reads the prior answer and checks relevant live units. The archive still contains every version.
- UI-FIN-04 through UI-FIN-06. Failed reads have explicit recovery actions. Independent postings require a confirmed retry after unrelated changes. Rules and production inputs require a fresh comparison. Invisible characters cannot make historical shift groups indistinguishable.
- WS-16, UI-WS-10 and UI-WS-11. A skipped shift blocks a new prompt while preserving existing runs. Journal filters revalidate selected items, including historical shifts, after a revision change. A busy writer does not invalidate the draft.
- [Build 30 Compact](https://github.com/vhizu/Worktact/actions/runs/52343504226/job/161892611951) failed three journeys at the name or rounding controls. Verify the separate rounding rows, the two additional restored earnings views, the form editor and the labelled journal preview on both sizes. The revised matrix requires 553 ordinary methods, 20 UI methods and 106 screenshots per size for UI.
- [Build 31 Pro](https://github.com/vhizu/Worktact/actions/runs/52343558708/job/161892800610) passed the inventory flow and 509 ordinary methods. Two keyboard dismissal steps were blocked. Check the exposed keyboard action and the two new field screenshots on each device.


## Finance and Workspace recheck

- Both gates remain open. Device packaging passed for builds 26–29. Build 26 encountered repeated failures when selecting rounding. Builds 27–29 saw slow or unavailable accessibility snapshots and timeouts. [Build 29](https://github.com/vhizu/Worktact/actions/runs/52158600651) passed the 509 ordinary checks on Pro but failed 17 of 20 UI journeys. The available 32 frames from builds 28–29 were insufficient for visual sign-off. UI-WS-07 needs a fresh compact screenshot of the template editor.
- Candidate bcf2dd6 started four paired [simulator groups](SIMULATOR_MATRIX.md). The Pro job of [build 30](https://github.com/vhizu/Worktact/actions/runs/52343504226) was cancelled before a machine was assigned. The [build 31 device job](https://github.com/vhizu/Worktact/actions/runs/52343558708/job/161892800804) passed. No group is a substitute for the full set on a single revision.
- Independent review rejected bcf2dd6. Verify FIN-11 through FIN-15 on the replacement candidate. These cover expired custom periods on Today, receipt overflow, same-name shift types, bounded statement reads and skipped civil dates. UI-FIN-03 requires earned amounts before forecast and the settlement after it.
- Schema 7 indexes the unused portion of receipts by owner and currency. Restore rebuilds balances from original decisions. Statement reads include configuration and selected postings. The profile operation list uses 32-row keyset pages. Corrections reload each affected period and validate the original revision. Saving a rule or input rechecks cross-period unit assignments.
- Recheck WS-11 through WS-15 for separate scheduled alerts in one shift, explicit draft review after a background save, linked skipped shifts, editing 800 fields and restoring a large catalog. UI-WS-08 and UI-WS-09 cover labelled values with units and distinct choices for same-name templates.
- Isolated Windows checks passed 432 domain tests in 56 suites. The separate SQLite adapter run passed 127 checks in 22 suites including 24 overlapping domain checks and 14 local probes. These checks do not exercise native GRDB, PDFKit or ImageIO. Verify all native tests, both simulator layouts and independent reviews on the next candidate. Integration is pending those gates.

## Current work

- [Build 21](https://github.com/vhizu/Worktact/actions/runs/52128815508), d61fa67fc791f9b98ec47b310ff42461517535a8. Independent technical and UI assessments passed Core on this exact revision. Pro 270/270 and Compact 8/8, no skips, 94 verified screenshots. UI-C08 passed for both languages across 30 Today states. A device runner was unavailable on the first attempt. The device-only retry passed on the same commit. Verified unsigned arm64 IPA SHA-256 0966d3ddd708932995abfece759473d320d7172246fa1b775519bff89fcc0229. Physical installation, VoiceOver, Reduce Motion and real notification delivery remain open.
- Finance and Workspace in progress. Independent review closed WSC-01 through WSC-03, WSF-01 and MBA-01 through MBA-03, including marker casing, failed reads, replacements and orphan files. This revision reconciles tracked shifts with earnings and adds schema 4, stream format 3, protected attachment files and atomic module writes. Windows Swift passed 344 domain checks and 41 SQLite adapter checks. The adapter does not exercise Apple SDK frameworks or GRDB itself.
- Build 22 caught a duplicate Swift type. A name check now runs before the build. [Build 23](https://github.com/vhizu/Worktact/actions/runs/52139185833) produced an unsigned iPhone package, but both test targets failed on the overtime fixture's integer type. [Build 24](https://github.com/vhizu/Worktact/actions/runs/52142393646) retries the complete suite after the explicit Int64 fix.
- Through d168907 the module candidate includes opt-in alerts, recovery of missed checklist starts, future pay edits and browsing archived records. Schema 5 records profile inactivity. Schema 6 records workspace pauses. Only the first activation may have an unknown previous stop date. Automatic recovery does not fill this gap. SQLite adapter checks passed 92/92 in 11 suites with overlapping domain coverage. The native migration, GRDB, photo and accessibility paths still require verification.
- Independent finance review through e18d9a1 verified that moving a payment reminder keeps the 720 accrual, 350 payment and 370 balance in one period after recovery. WSA-03 and WSA-04 rechecked successfully. Repeat WSA-01/02/05 for history, WSA-06/07 for inactive intervals and WSA-08 for republication during recovery.
- Build 24 produced a verified unsigned arm64 IPA, SHA-256 cd2044e627af4c1b1007adb43c901b64b3868480f27d7ca0d0508669a5765bd1. [Build 25](https://github.com/vhizu/Worktact/actions/runs/52144361439) did not receive device and Compact runners. No conclusions about those targets can be drawn from that run.
- Through 2993e73 the independent technical checks for WSA-01 through WSA-10 cover archival, checklist recovery, revisions and ownership. UI-FIN-01 and UI-FIN-01a now compare real periods and reject new conflicting premiums even where an earlier conflict remains. On fd3b91e an independent Windows check passed 299 assertions and 217 tests. The UI still needs verification on both native sizes.
- UI-WS-01 adds an explicit per-record version transfer. UI-WS-02 covers localized flag values and search. Windows Swift 6.3.3 passed 406 domain tests and 95 SQLite adapter tests on 2993e73 with overlapping coverage. Repeat independent review of transfer safety. Verify actual GRDB migration, attachments, search, payment replays, forecast and export on Xcode.
- Build 24 Compact passed 8 UI tests and failed 5 at row lookup, with 48 screenshots. Pro timed out. Core screens passed a regression review on SE. UI-FIN-02 flagged a white switch track in dark mode. UI-WS-03 flagged the journal search placeholder. Verify the new switch tint and persistent label on both sizes.
- [Build 26](https://github.com/vhizu/Worktact/actions/runs/52151222071), 4e2da17, passed device checks. Verified unsigned iPhone SHA-256 c5e51dd33029e10707bd7a039eb7c211425c2bbcc86b902d1c10b79637b21ce3. Independent isolated technical review passed WST-01 and UI-FIN-01b for explicit record transfer, payment preservation and future premium conflicts. The two native simulator jobs are pending.
- Through 141ec93 independent technical rechecks passed FW-REM-01 and CI-HARDEN-01 on 3240fdc. Failed database reads still allow safe cancellation of disabled module reminders. Diagnostics admit only source identifiers, bounded locations and typed counts. Windows Swift passed 407 domain tests and 97 SQLite adapter checks including the quick entry scenario. These overlap. Real GRDB and notification delivery require Apple checks.
- Build 25 Pro hit the runner time limit before returning results. [Build 27](https://github.com/vhizu/Worktact/actions/runs/52154005237), c208004, passed the device build. Verified unsigned iPhone SHA-256 b0280840c6f3332f7eb04a23e4ed846bae72d0c6548f71473959793f2a7f59df. Both simulator jobs started. Independent technical review passed the quick entry and transfer fixture across three database opens. UI-FIN-02 and UI-WS-03 passed code review and still need images.
- CI-ORACLE-01 checks all named Swift Testing and XCTest methods in addition to the summary counts. The exporter rejects duplicate evidence. Independent synthetic checks reproduced the earlier problem and rejected inconsistent results after the change. Confirm the native parameterized test tree on Xcode.
- Through 61648e0, inventory codes are retained by revision, searchable and exported. CAT-01 and UI-WS-04/05/06 cover localized menu collisions, historical labels and literal search. Retest spaces, historical names on different pages and accessible labels. An interrupted schema 6 migration now has an explicit rollback and retry test. Windows Swift passed 413 domain tests and 106 checks on an overlapping SQLite adapter suite, including eight migration scenarios. No Apple framework or GRDB result is implied by these runs.
- Require 509 unit and integration tests, 20 UI tests on each size, zero skips and 102 synthetic screenshots per size. Two simulator workers can run separate UI classes. Repeat independent technical and visual review on the same commit, including all nine field editors, inventory, Today shortcuts, version transfer, ordering and the editor checkpoints. Finance and Workspace remain open. Integration and release gates remain open.

## Previous Core checkpoints

- [Build 20](https://github.com/vhizu/Worktact/actions/runs/52121921226) 584641f passed technical review. Pro 270/270, Compact 8/8, no skips. Device built, unsigned IPA SHA-256 e4c8e1f817884e2404e1f87a83f2b541d240de38819fb72e921c98a7ab809a48. Independent review of 94 images closed the selector, rest isolation, month rollover, time totals, keyboard and contrast issues. UI-C08 failed on both devices. The navigation background obscured the large Today title in 18 images.
- Verify the inline title before and after scrolling on both sizes and in both languages. A new visual check compares light and dark pixel coverage at the center of each fixed navigation bar. On the previous four welcome images coverage was zero, compared to 301 and 458 square points when the title was visible. Also check short completed intervals and selection labels when two shifts have the same name and start. Keep all 270 and 8 native tests, 47 images each and independent review on the same commit.
- Isolated local work includes pay reconciliation and reporting, journal and checklist editors. Pay logic passed independent checks at 25a4060 and CSV and posting drafts at edd72fc. Workspace issues WS-01 through WS-03 and adapter scope were addressed in eaf4d00. Revision validation at 1a9a0c7. 280 Windows tests passed in 43 suites. These changes have not been wired into the app or verified on iOS. Repeat independent Workspace checks and the native builds before integration.

- [Build 18](https://github.com/vhizu/Worktact/actions/runs/52031609735) and [build 19](https://github.com/vhizu/Worktact/actions/runs/52033137569) both packaged arm64 and passed all 8 Compact scenarios. Pro passed 269 of 270. Only check-select-b failed, after the first shift started a break. Independent review of all 85 images on 2aed482 confirmed the second row behind the navigation bar before scrolling. UI-C07 and the original UI-E01 and UI-E02 passed. New observations include the floating keyboard button covering adjacent controls and low title contrast over an inverted card.
- Verify the next candidate on both sizes. Keep the A to B to A assertions, require a clear tap target and check readyB, afterB, returnedA, the next month of the saved cycle and the editor inset. Require 270 Pro tests, 8 Compact tests, no skips and 47 synthetic images per device. Await independent technical and visual review of this SHA before declaring Core accepted.

- Latest implementation d773819. Foundation accepted at 32cf74b. Core remains open. Require 270 tests on Pro (262 unit and integration plus 8 UI), 8 on Compact, no skips and 43 named images per device. Check the workflow for this revision before starting another run. Repeat technical and UI reviews on the same SHA, including the multiple-shift selection, split editor, expanded month, consent, exact totals and keyboard. Do not use the prior device build as evidence for a newer revision.
- [Build 15](https://github.com/vhizu/Worktact/actions/runs/52025551927) Pro passed 236/237 and yielded 37/38 screenshots. Explicit selection failed before the final screenshot. Native editor review found UI-E01 (keyboard edge) and UI-E02 (trial notice contrast). 3306381 addresses these, adds a keyboard clearance check and explains when the finish timestamp is taken. Verify on both screen sizes.
- [Build 16](https://github.com/vhizu/Worktact/actions/runs/52028556252) Pro passed 248 unit and integration tests. Accessibility initialization failed before any UI scenario. 44c9a62 retries the entire suite once on a fresh simulator only for that runner error. Test failures, skips, count mismatches and missing images still fail the job. Run python3 -I -B scripts/test-summary-check.py to verify classification.
- [Build 17](https://github.com/vhizu/Worktact/actions/runs/52030064284) revision 898bd9b. Independent Windows review closed CORE-RANGE-01 and CORE-REM-01/02 and compared 74,767 calendar windows. CORE-RANGE-02 identified profile-local dates outside the supported years. 2bb0a44 verifies the zone even on disabled calendars and archived profiles, independently rechecked in 42 cases.
- Journal model on 0b87799 passed independent checks of revisions, typed data, object history, downtime, file handles and bounded queries. JD-01 and JD-02 closed. 136 traversals of 5,301 records. This is isolated logic. A repository will need to supply current rows and scoped link sets within a transaction, verify each file and owner, retain old revisions, and use a read generation with (occurred, UUID) keyset pagination, reading one row beyond each scan budget. No persistent journal, pay records or system integration yet.

### Build 17 preparation

- Candidate 5d953e4. Repeat independent technical review of CORE-RANGE-01 and rollover changes, then repeat UI review on the exact candidate. Expected 262 Pro tests, 8 Compact tests and 43 screenshots each. Keep Core open until actual native evidence covers both setups.
- [Build 14](https://github.com/vhizu/Worktact/actions/runs/52022011374) Compact passed 6/7 with 29/34 screens. UI-C05 and the selected profile passed review. UI-C04 lacks an expanded month, UI-C07 reproduced and split type editing stopped between the second day and second interval. ef77bf5 moves keyboard actions out of lazy rows, adapts the month picker and adds named checks and captures.
- [Build 16](https://github.com/vhizu/Worktact/actions/runs/52028556252) device passed at 28dea86. Unsigned device arm64, 5932959 bytes, SHA-256 8c4c105fb4560e5235c7bbd3f36762f4505df3f6fa49d18421660b9bc0b315eb. WRM-01/02 passed at 1ca8b0c. Independent technical review found a missing lead reminder and conflict notice beyond the initial 35 days. Both reproduced and closed on be00801. CORE-RANGE-01 required rejecting unreadable date bounds before restore and eliminating repeated walks of sparse multi-day shifts. New SQLite regressions passed in the local 27-test adapter suite, including preview rejection and a conflict near the end of a 450-day extra.

### Previous candidates

- Core Gate remains open at 1ca8b0c. Build 13 Pro reached its runner limit. [Build 14](https://github.com/vhizu/Worktact/actions/runs/52022011374) Pro passed 192 of 193 and produced 33 of 34 screenshots. Independent Pro review verified UI-C01 through UI-C03 and the consent heading. Failure between multiple and selected, plus UI-C07 on fractional boundaries. Repeat after e22758a and 90ed369. Verify both selections, isolated break state, summary, calendar dates and Compact large text. Require 256 and 8 native tests and 40 named screenshots per size on the next candidate.
- [Build 15](https://github.com/vhizu/Worktact/actions/runs/52025551927) device passed on 2de396f. Seven files, unsigned arm64, 1554 localized values, SHA-256 5eac68a981c9f78cf19d7088c8dd526d6220e079c295f13bd7e5aae6f1729e37. Independent isolated replays closed FI-03/04 and MQ-E5. Native editor review pending.
- 20eca81 and 403efdc closed CAL-HIST-01. Independent checks included 51,390 date comparisons in 443 time zones and dense patterns intersecting on day 4086. b2d3d6b and 3e7de82 use exact date and night coverage for pay. MQ-C1 closed on 3e7de82 with 32,459 independent comparisons. The repeated minute now pays both base and premium.
- Isolated checklist logic bd2e8b6 rechecked for required items, version identity and stable occurrence keys. e4fb197 adds reminder projection. 1ca8b0c addresses WRM-01/02. Repeat independent checks of precise boundaries and daily warnings. No persistence or system delivery for these modules. Windows Swift 219 tests in 35 suites passed. Connect dependent modules only after Core acceptance.

### Earlier checkpoints, superseded where updated above

- Local candidate passed 200/200 Windows domain tests in 33 suites. The separate SQLite adapter passed 23/23 through 50ebd26. Independent recheck of 50ebd26 closed FI-03 and FI-04, including 924 repeated and 930 missing clock times. This revision separates multiline audit explanations from single-line codes and labels for MQ-E5. Independent history replay pending.

- Core Gate still open. Build 12 Compact passed 5 of 7 with 23 of 31 captures. Draft exit and the second day of the split schedule were incomplete. Check the keyboard, the selection after scrolling and both next-day intervals. Build 13 Compact failed on initialization. Build 14 device verification succeeded, simulator results pending. Next candidate requires 237 tests on Pro, 8 on Compact, 38 synthetic captures on each. No paid services or external capabilities.
- 2c714a8 closed MQ-P1 and MQ-R1 to R3 in independent rechecks. Pay CSV requires the applied version snapshot. Timestamps use the same nearest-even millisecond boundaries as the calculator. Preserve the unit or basis even on incomplete lines. Calendar recheck passed 7,197 comparisons including half-hour and two-hour transitions. Export recheck passed 36 historical bindings, 5,010 timestamps, 440 units and 270 CSV cases.
- Independent native form and pay drafts at b0aebf0 and 0738ad4 use Foundation profiles and pure calculations. 66ccaba adds temporary editors in the optional tabs. Closing a trial discards its contents. No live journal, attachment store, payroll writes or use of unapproved attendance data. The inner field editor applies changes only to its containing draft. 0cc4fe5 adds new UI evidence requirements.
- b56e4ea fixed FI-01 and FI-02. Strict civil picker inputs, blocked invalid edits and original timestamp fallback verified on Windows. 50ebd26 handles FI-03 and FI-04, pre-standard offsets with seconds and a rollback across midnight. Repeat independent verification. 4bf31bb passed MQ-E1 to E3 and currency consent, MQ-E4 reviewed statically only. MQ-E5 needs separate validation for multiline explanations to keep existing adjustment history readable. Run the new regression and independent replay. Native layout and keyboard interaction still require review.

- [Build 14](https://github.com/vhizu/Worktact/actions/runs/52022011374) verified on device target. Unsigned iPhoneOS arm64, 5,001,644 bytes, SHA-256 283fe395aaf008f41d5c76f97e9c9197be5dc6e6b9179c1aa3355964b8927584. Standalone form and pay breakdown CSV encoders guard formula text and separate revisions, incomplete amounts and forecast types. No file picker, PDF, reconciliation or database connection for these encoders yet. Local Windows Swift 166/166.
- Local technical review passed on 32b6581. 443 work zones validated, nine malformed JSON inputs rejected, earlier six record kinds round-tripped. Beyond the displayed horizon, two dense cycles of lengths 61 and 67 spent all supplemental checks on disjoint shifts. Skip disjoint wall-clock windows when the zones match. Regression detects day 4087 with regular hours 06–07 and 16–17 and the last day 09–10. Windows 163/163. Native and visual evidence still required.
- [32b6581](https://github.com/vhizu/Worktact/actions/runs/52022011374) under independent technical and native verification. Further isolated period calculations use the accepted calendar only. Monthly start with short-month handling, recurring N civil days and custom ranges, relative payments and reminder times. Windows Swift 162/162 in 28 suites, including 496 monthly transitions, a DST fold and a missing local reminder time. No live payment records or notifications.
- Run 52019220350 Compact failed before UI tests, zero passes and no captures. Xcode reported a timeout waiting for the simulator accessibility service. Retry once only on this runner initialization failure with zero passes and zero skips. Preserve the failed bundle on the runner and execute the entire suite on a new simulator with the same appearance and size. Any scenario failure or mismatch still fails CI. Next candidate expects 193 Pro and 7 Compact tests, 34 captures per device.
- Independent review closed MQ-T1/T2 and the Apia case at 3c6c973. Native archive reads now reject duplicate JSON members and discarded fields at the boundary before replacement (FM-03). Added escaped-key and valid-digest envelope regressions. Windows 157/157 domain and 23/23 SQLite adapter. Verify legacy and full snapshots on Xcode.
- MQ-T1 requires explicit eligibility on paid work for overtime and custom premiums. MQ-T2 shares the validated work-zone parser with forms, profiles, shifts and policies. Added malformed zone replay and missing Apia date regressions. Local pure tests 156/156. Repeat independent checks.
- Standalone typed forms logic and [schema policy](FORMS.md). Independent recheck closed FM-01 invisible values and FM-02 invalid offsets. Swift 154/154. FM-03 requires rejecting duplicate and unknown fields at the archive boundary. No journal, attachment, database or UI integration. Separate clock review at da5fdb9 found missing external pay eligibility could look like zero (MQ-T1) and accepted a malformed zone (MQ-T2). Correct these before integration.
- Pro [6031129](https://github.com/vhizu/Worktact/actions/runs/52016119939) passed 135/135, no skips, 31/31 captures. Independent review of nine new Pro states passed including selected profile, split shift setup and explicit consent. UI-C06 asks for a clear selection confirmation and one heading for consent. Updated both, added a check for both upcoming intervals after restart and a dedicated capture. Verify 34 screenshots on each size at the next candidate.
- Isolated arithmetic extension at 03c08bc plus this change uses Foundation intervals and the accepted night-band algorithm. Pure Swift 135/135 including time-zone folds and gaps, rates across midnight, paid and unpaid rest, corrections, cancellations and repeated changes. A test initially expected the base as gross despite an active night premium. The regression checks both amounts. No integration with the application or factual records.
- [68024f7](https://github.com/vhizu/Worktact/actions/runs/52019220350) build 13 passed unsigned device verification, SHA-256 a06a98ca0ab3559e91f2ee0d620bc581275591438b91f5c72d8a17030fc2c8f6, 980 localized values. Independent recheck at 96ecf3b closed WR-05 and SEC-01 including 07:59:59, 08:00:00 and 08:00:01. Further regression 61/67 had its first clash on day 4087. Project occupancy beyond the continuous check and inspect up to 128 supplementary candidate dates per pair. Show the continuous boundary in the rule review and cancellation screens. Windows Swift 129/129. A bounded preview cannot exclude every later clash.
- Sparse pairs now search the joint cycle up to 3,660 days, while still checking at least one full pass of either pattern plus two days and a 400-day seasonal window where applicable. Stop at the next version or first witness. Further recurrence collisions and future time-zone changes remain possible. Manual and extra dates are checked independently. 129/129 pure tests include a first overlap on day 667 for 23 and 29 day cycles.
- bde7767 checks the continuation of every interval crossing the outgoing version boundary. Added a distant 07–09 clash, adjacent 08–09 control and store-level consent regression. SEC-01 uses one display rule across shift, history, month and period statistics. Overlapping fact unions retain their own net time. Windows 128/128 pure and 22/22 SQLite adapter tests passed. Repeat independent review and Xcode verification.
- [68024f7](https://github.com/vhizu/Worktact/actions/runs/52019220350) undergoing macOS verification. Independent review reproduced WR-05, a night spilling past a distant scheduled version, and SEC-01, inconsistent display rounding in reports. Core remains FAIL. Fix both and repeat the boundary cases.
- In parallel only isolated arithmetic and CSV utilities. No connection to shifts, UI or storage. Windows Swift 6.3.3 passed 127 tests in 23 suites. Separate math review verified corrections for display-only labels, ratio bounds, repeated payment allocations and Unicode formula handling. Recheck in the integrated app before accepting Finance. See [arithmetic policy](ARITHMETIC.md).

- Compact 413bec4 ran 4/6 with all 23 available screenshots exported. Timeout in the appearance scenario after the discard capture. Visibility assertion after the calendar capture. Shorten the scroll to the selected date action and dismiss the keyboard before the choice dialog. Recheck on both sizes with the same assertions.
- [6031129](https://github.com/vhizu/Worktact/actions/runs/52016119939) device build 12 verified arm64 unsigned, seven files, SHA-256 c1727fed95b9fb2d9919aa39bf6cf011b68a12c4cdf276fd9d5edeb05138fb0b. Pro and Compact pending. Added the custom split shift scenario. Expected 135 Pro, 7 Compact and 31 screenshots per size.
- Native results from earlier revisions. 1516ac4 Pro 118/119, timeout in profile navigation after the settings capture. Compact 3/5, timeout during draft cancellation and failed visibility assertion after the schedule relaunch. No skips. Independent UI FAIL, 19 Pro and 18 Compact captures inspected. UI-F12 passed. 413bec4 Pro 126/126, zero skips and all 26 screenshots including concurrent work and correction from history. The navigation timeout did not recur on Pro.
- UI-C01 inconsistent displayed whole seconds addressed in c42109c. UI-C02 system week start, UI-C03 explicit rest days, UI-C04 accessible month overview addressed in a35901c. UI-C05 contrast under the native tab bar, controlled test scrolling, relaunch checks and separate totals and schedule preview evidence in f3ca2e7. Also found a missing weekday row in Pro 413bec4, addressed in 8f0b451. Recheck on actual images. Local Swift 103/103 domain, 21/21 SQLite adapter. The next revision expects 137 Pro tests, 7 Compact tests and 33 named synthetic captures on each. The Core gate still needs both independent reviews and complete native results.

- Local technical recheck on 25c2d1d passed DATA-03, DATA-02b, DST pagination, conflict rollback, selected backfill, restore and repeat without duplication. 100 domain tests, 71 commits and 337 file versions inspected. New cross-profile review in 672ee3b passed 101 domain and 21 SQLite adapter tests. Next check the same code under Xcode and obtain independent technical and visual verdicts. See [Core](CORE.md) for behaviours, limits and checks.
- Device build 11 passed, verified unsigned arm64, seven files, SHA-256 0415f55a79664abf8f9a562669e99581c97b6a4de946cc77628ec73094fee965. The two technical issues below were fixed after that build.

- [413bec4](https://github.com/vhizu/Worktact/actions/runs/52013549537) independent technical review verified the five prior fixes. Gate remains FAIL. DATA-03 accepted unrepresentable end dates in long cycles or imports, DATA-02b missed impossible intermediate audit events. 343347e now pages historical review, stores only explicit selections and commits them in a single transaction. 1afc22e checks every occupied day, rehearses startup on a disposable restore, checks event ordering and terminal transitions. Local Windows Swift 99/99 and SQLite adapter 20/20 passed. Recheck these changes on the next candidate, including a real split type, consent and restart.

- Isolated persistence [7165e86](https://github.com/vhizu/Worktact/actions/runs/52009780169) passed device, Pro 104/104 and Compact 3/3 tests.
- Integrated candidate [1516ac4](https://github.com/vhizu/Worktact/actions/runs/52012181270) passed device packaging, 906 localized values, SHA-256 a558924caa6f9070df1d2c06f20f866b98ea5de20d3d0510ed6cdae9bc74d802. Simulator targets 119 and 5. Independent technical review FAIL. WR-03b verified. DATA-01 could save a row exceeding archive limits. DATA-02 accepted inconsistent event history. WR-04 missed conflicts crossing the end of a two-week preview. CORE-HIST-01 and CORE-STATS-01 required historical access without the calendar and arbitrary period totals.
- Corrections pending recheck. a4a3548 tracks logical archive space transactionally, 3c9f3ff validates audit chains, 1c26a65 covers outgoing tails, 05d070c adds paged period reports, 68457ad exposes history and statistics even with the schedule module disabled. Windows Swift 6.3.3 passed 97 domain tests and 17 store tests with a local SQLite adapter. Native GRDB, device and independent reviews on the same revision remain required. Simulator-only scenarios also exercise two concurrent profiles and correction from history.

## Accepted Foundation

- Candidate 32cf74ba00902f77d2a1e1bf70908178e62ac8d8, [run 52005837597](https://github.com/vhizu/Worktact/actions/runs/52005837597). Independent Technical PASS, UI/UX PASS, coordinator PASS. Xcode 26.3, iOS 26.2. Pro 92/92 (76 pure, 9 storage, 4 migration, 3 UI), compact SE 3 3/3, zero failures or skips. Device build 8 unsigned arm64 passed. Scanned 36 commits, 175 file versions, seven packaged files, both languages and 28 synthetic screenshots.
- UI-F05 through UI-F11 verified on both sizes, native profile editing, adaptive tabs, themes, module and card preferences, restart. UI-F12 low risk, wait for enabled launch controls before capturing the first screenshot. VoiceOver, Reduce Motion, extended accent and long-name matrix, real Files provider, device signing and physical installation remain for Integration and QA.
- [7165e86](https://github.com/vhizu/Worktact/actions/runs/52009780169) verified isolated storage before the live Core integration. Later gates remain open.

## Review record

- Technical and UI reviewers rejected be0e251. Safety snapshots were inaccessible in the app, oversized writes could break backup, interactive shell previews had no open database, retry showed stale errors and some secret patterns were missed.
- Both reviewers rechecked 552d612. Source fixes verified. Windows Swift Testing 6.3.3 passed 17 tests. Node checks passed for SQLite DDL, rollback, synthetic privacy negatives, history and index. Native gate BLOCKED pending macOS evidence. [Run 51993914831](https://github.com/vhizu/Worktact/actions/runs/51993914831).
- Added diagnostics with a fixed whitelist, a test for interrupted initial migration and a repeatable Windows test command. Windows domain run passed 18 tests. Queue fallback to macOS 15 with Xcode 26.3, retaining iOS 26 deployment and both simulator sizes.
- Real simulator run [be0e251](https://github.com/vhizu/Worktact/actions/runs/51993472093) on Xcode 26.5 had 17 passed and two failures (night boundary assertion and UI navigation). The first profile was saved. Independently reviewed light welcome, editor with keyboard and Today screenshots. UI-F05 found a truncated editor title. UI-F06 flagged weak navigation cues. Addressed in 3b83897, awaiting new screenshots.
- [362f70f](https://github.com/vhizu/Worktact/actions/runs/51994350410) built the simulator app with Xcode 26.3. Test target compilation stopped at throwing calls in migration assertions. Fixed in da16e8b. Runs 51993914831 and 51995361693 failed to acquire hosted ARM runners. Switched to standard macOS 15 Intel for the next candidate, still targeting iPhoneOS arm64.
- Independent technical review at c4cd36c reproduced 30 Swift domain tests and the privacy and SQL checks. C-REST-01 duplicate decoding addressed in 175fbff. Local Windows domain run through 692cd3c passed 35 tests in six suites. Calendar and break calculations are pure and separate from persistence and presentation. No automatic work history or payments are created.
- [c4cd36c](https://github.com/vhizu/Worktact/actions/runs/51996040215) tested on iPhone 16 Pro with iOS 26.2. 42 passed, one failed, zero skipped. No reliable identification of the failure in that log. Device package rejected at metadata validation. UI review of all nine synthetic screens verified restart, navigation to each section and RU/EN. UI-F05 and UI-F06 remained open on this build. UI-F07 detected indistinguishable disabled controls in card ordering.
- [f56e8ea](https://github.com/vhizu/Worktact/actions/runs/51999521633) corrected target-level device family, UI-F07 and enabled safe failure identifiers. Device build 6 passed on Xcode 26.3, SDK 26.2. Verified unsigned Mach-O, arm64, device platform, metadata and archive digest independently. SHA-256 e2c187a8c63dbe7ba0496eb9ce9132e612347a92b4da3e931fc6af1c62f2a476. Simulator evidence pending. Technical review confirmed P-01 to P-04 calendar fixes by 7445d25 and the C-REST-01 correction. Independent audit passed on 19 commits, 119 file versions.
- Isolated attendance calculations in ade32f1. 44 tests passed in seven suites using Swift 6.3.3 on Windows, including consent boundaries and rest correction. No integration with storage or UI yet. 403724b separates upcoming simulator checks and requires complete test counts and 14 named screenshots per size (CI-01 and CI-02).
- Independent inspection verified all seven files of unsigned build 6, including all 210 localized values. [Local iPhone procedure](LOCAL_IPHONE.md). 5a02528 adds catalog and binary localization checks. No signing, physical install or cloud validation.
- While waiting for native acceptance, isolated computations only. e464783 and ac9f308 add schedule drafts and calendar projections. 1fc3ace, 7d32ab5 and 7bfe514 handle shift selection, clock rollback and intervening conflicts. The preview checks both boundaries and pages through the gap, retaining the first conflicting page. UI must request the individual ranges for full conflict details. 326a84c prepares reminder changes without calling iOS services. 424a789 measures elapsed work and user-defined local night periods. No Core UI or persistence is connected.
- Technical recheck d78f935 on Swift 6.3.3 Windows reproduced 70 tests in 11 suites. T-01/02 and S-01/02/03 verified. Confirmed the privacy scanner with 31 commits, 159 path and blob pairs, 68 indexed files and synthetic negative cases including Git replacement. Latest domain run at 424a789 passed 74 tests in 12 suites. Foundation e8350eb adds transactional draft validation and two pending native tests for stale writes and a clean restore.
- Independent technical Foundation Gate passed on f56e8ea (run 51999521633). iPhone 16 Pro passed 51 of 51, SE 3 in dark appearance and accessibility-large passed 3 of 3. No failures or skips. Seven storage and four migration tests passed. Technical QA checked the logs and metadata of 28 PNG files. Independent visual review confirmed UI-F05/06/07 fixes but rejected the same SHA for UI-F08 (truncated card actions), UI-F09 (dark switch contrast) and UI-F10 (compact first-launch actions obscured). UI-F11 requests an explicit return to the draft. Overall Gate FAIL pending visual fixes and new evidence.
- Technical recheck e99bfe4 passed 76 of 76 Windows tests in 12 suites including R-01 (fractional reminder times) and W-01 (unrelated missing night boundaries). [0faa76e](https://github.com/vhizu/Worktact/actions/runs/52004985327) adds tab assertions and a split test matrix. Its UI predates the visual findings.
- [32cf74b](https://github.com/vhizu/Worktact/actions/runs/52005837597) addresses UI-F08 through UI-F11. Device build 8 passed with 210 localized values verified and only the expected seven files in the IPA. SHA-256 fec7adcc88c537ce0ff324146385c0adf4cff0e269f2257e9424c9dc90fd2303. Next verify 92 and 3 native tests, repeat both independent reviews on the new UI candidate and compare 14 screenshots per size. No formal Core transition until Foundation acceptance.
- Separate data-layer preparation after technical acceptance. The tracking schema (f6d0957) is not registered in the app yet. Header and session storage (1ffffac), versioned calendar queries (6ad1631), indexed boundaries (1da3bc1), operations and replay (ffb9b89), record stream (bdb9574) and manual-date conflict fixes (4de3a5d) are isolated. The actual use of the tables requires the later app migration, unified archive and repository integration.
- Independent SQL review closed SQL-01/02/03. Run `node scripts/tracking-schema-test.mjs` for production query plans and rollback checks against 60,000 synthetic rows. Windows Swift tests passed 82/82 in 13 suites. A separate local Windows SQLite 3.53.4 adapter exercised the SQL on synthetic transactions, including 15 missed shifts over three pages, 19 audit events, 41 restored records, conflict rollback and explicit confirmation. These checks do not cover GRDB integration. Repeat WR-01/02/03 review with the integrated store.

- Run 52004985327 finished with both simulator jobs passing (92 and 3), device runner cancelled. Run 52005837597 passed Compact 3/3, 14/14 synthetic screenshots. Independent UI review verified UI-F05 through UI-F11 on SE with accessibility-large. Technical review verified the device package, repository scan, localizations and Compact evidence. Waiting for the Pro result on that same revision.
- Isolated storage checks through bd7eaf5. 280e38b, fa1988d and a99ed8b prepare bounded records, integrity verification and read-back comparison for backup. b4e8478 and 7357285 prepare range queries and sparse upcoming starts. WR-01/02/03 rechecked by technical reviewer, WR-03b (a cancelled rule exposing a distant manual conflict) addressed in 3ee8eff with regression. 86/86 pure tests, 15 suites on Windows. Local Swift/SQLite adapter also exercised active archive rejection, stale command retry, dashboard deadline and overlap results. New data-layer files remain disconnected from the live schema pending Foundation acceptance. Verify on Xcode before connecting, then repeat tests against the actual repository.

## Stage order

1. Foundation owns profile identity, preferences, schema migrations and backup, application shell and design tokens. Validate open, restart, archiving, rollback, module visibility, Dynamic Type and themes.
2. Core follows Foundation. Resolve bounded local calendar ranges into distinct occurrences and separate actual intervals. Exercise DST, split and long shifts, overrides, opt-in catch-up and break accounting.
3. Finance depends on accepted facts. Validate exact Decimal components, version boundaries, pay periods, forecasts, payments and exports.
4. Workspace depends on stable profile and fact identifiers. Exercise immutable template versions, typed values, local numbers, attachments and repeated checklists.
5. Integration adds external surfaces, system services, full archives and conflict-aware optional sync. Physical capabilities require separate evidence.
6. QA runs cross-feature, accessibility, performance and migration regression. No automatic release.

## Boundaries

The app owns composition and navigation. SwiftUI observes presentation state. Domain value types and use cases do not import UI or SQL. A serialized repository owns migrations and transaction boundaries. Profiles have stable UUIDs. Selection and default profile are separate foreign keys. Modules and card order remain independent of work history. Use optimistic revision checks for drafts. Store actual time as instants, repeating plans as calendar days and wall times in a stable work zone. Never derive elapsed work from tick counts.
