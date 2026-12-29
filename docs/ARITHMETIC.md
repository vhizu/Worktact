# Pay calculation policy

`try PayCalculator(rules).calculate(facts)` evaluates one period, one currency and one set of active rules. It returns an estimate and ordered component lines. The caller selects the period, allocates units, reconciles overlapping work and supplies disjoint paid segments after unpaid breaks. Segment lengths are positive integer milliseconds. The calculator has no dates or storage.

## Bases and order

- All listed bases add together. Hourly pay uses total milliseconds divided by 3,600,000. Piece pay requires an explicit quantity for the chosen unit.
- Full salary and period amounts apply once per evaluation. A proportional amount uses the supplied earned and target values for the selected measure. A share must be between zero and one with a positive target. Time measures require whole milliseconds.
- Each per-unit component counts distinct UUIDs in its selected list. Use a shared UUID for parts of one unit and distinct IDs for separately paid parts. Supply a separate eligible list for a conditional fixed bonus. Allocate full-period amounts and units only once across separate evaluations.
- Premiums match all required marks. An empty set matches all paid segments. Choose stacking, rejection with conflicting IDs, or a complete highest-first order. The winner replaces lower premiums only on matching segments. An hourly percentage uses the named original hourly rate and eligible milliseconds.
- Additions run in listed order using either the rounded base total or gross so far. Deductions follow in listed order using base, gross or the remaining amount. A percentage of 20 means 20%. A negative net is preserved. A negative percentage basis raises an error.

The editor asks for the number of distinct paid units. The user counts a split shift once if it represents one unit and assigns a unit to just one version across a rate change. The editor generates one identifier per counted unit. It cannot infer that parts of a shift belong together.

## Reviewing a negative deduction basis

A fixed deduction may already be due on a day with no paid hours. The strict calculator rejects a subsequent percentage of the negative remainder. A paid example alone cannot authorize a new conflict in a forecast under review.

When displaying an existing period, retain gross pay, the known lines and recorded payments. Flag the affected percentage and keep the deduction total, net and balance unknown. Continue calculating later independent lines. Amounts depending on that remainder stay unknown. Exports mark incomplete lines and totals. An explicit review of previous rules can repair the affected version. The replacement must resolve that conflict, preserve recorded payments and introduce no new conflict. Require confirmation before recording the historical decision.

## Precision and missing data

Money encodes a three-letter uppercase currency and plain decimal text with up to 18 whole and 8 fractional digits. One calculation rejects mixed currencies and negative rates. Products use Decimal with a conservative 38-digit precision guard. Exact unsigned 128-bit quotient and remainder determine rounding. Exceeding the numeric bounds raises an error.

Choose 0–8 fractional digits and nearest with ties away from zero, nearest with ties to even, down or up. Each component rounds once after aggregation. Totals sum the rounded lines.

Absent inputs produce incomplete lines and unknown dependent totals. Empty lists and explicit zero are known values. Invalid inputs throw `PayError`.

## Settlement

Call `PaySettlement` with a single reconciled actual estimate and the payments for one profile and currency. Adjustments carry a target period, direction and nonempty explanation. Negative corrected totals are representable. The input screen must show the result and obtain confirmation for credits or refunds exceeding the original amount before storage.

The transaction for a new manual adjustment reads its destination period, including work valued at the commit instant. If the magnitude of an affected gross, deduction or known net amount reaches 10^18, the adjustment must reduce that magnitude. Otherwise the transaction rolls back, including its event, index and revision. For a component with missing work inputs this protection applies to its signed adjustment subtotal. The displayed amount stays unknown. A different period has its own totals.

Read historical adjustments in their original order. Gross, deductions, net, payments and balance can cross the single-entry boundary during replay or after a later change in work. Derived sums and differences allow up to 29 whole and 8 fractional digits so a carry fits within Decimal precision. An out-of-range derived total cannot be encoded as a new entry. Corrections can bring a historical excess down over several postings without rewriting history.

A receipt can be allocated across periods up to its face value. The period balance is corrected net minus the amount allocated to that period. A negative result represents an overpayment. The unallocated total covers the supplied receipts once across all periods. Never add that total across reports.

## Version and time boundaries

`PayPeriodCalendar` accepts a day of month, a length in civil days with an anchor or an inclusive custom date range. A missing day of month is clamped to the last day of that month, then the next month is calculated from the original day. Recurring civil days extend in both directions from the anchor. Boundaries are resolved in the selected zone. Each configured payment date uses an explicit offset from the first or last included day, or a chosen day in a relative month. A missing local notification time raises an error. When the clock repeats, the earlier instant and its alternative are available for review. The schedule creates no payment transaction or system notification.

Every active external eligibility condition needs a supplied interval set whenever paid work is present. An explicit empty set means zero eligible hours. An absent key raises `missingEligibility` and the caller must show incomplete information. The rule editor must reject malformed work zones and nonexistent special dates.

`PayTimeline` keeps an ordered change log per profile. Adding, replacing or cancelling a version leaves old snapshots in the log. A change affecting the past needs a visible reason and must follow a separate impact review. No storage or historical recalculation is triggered by this code. Future cancellations reveal the preceding version. A gap before the first version has no known rate.

`PayClock` cuts the selected period at every effective instant, with inclusive starts and exclusive ends. Pass actual and forecast work separately after reconciling identities. A paid rest leaves the time intact. Unpaid intervals are removed once. Overlaps and out-of-bounds breaks require review. The version supplies its zone, optional local night band and special dates. The caller supplies explicit eligible intervals for overtime and custom marks. Elapsed time follows real timestamps, including DST. Round absolute boundaries to the nearest millisecond with ties to even before subtraction. No monetary value passes through a floating point type.

Aggregate segments by period and version before rounding. Never call the full salary or fixed component for every fragment. A later integration must collect explicit unit and allocation policies, preserve previously applied snapshots and project only the affected ranges after confirmation. The clock takes already resolved work. It has no dependency on shift records or a storage schema.

Night eligibility follows the local clock at each actual instant. Both occurrences of a repeated clock label qualify, with no premium in the intervening gap outside the band. Missing boundaries of a band intersecting the work require review. Use the period's exact coverage for date-based reports even when local midnight repeats.

## Export

`CSVRows` emits comma-separated UTF-8 with CRLF record boundaries. Text and headers are quoted, internal quotes doubled, NUL replaced with the replacement character and a leading apostrophe added for formula-like text. Numeric cells require validated numbers. Use a CSV reader configured for comma delimiters and double quotes. This format is for reports. Use the native archive to preserve original strings exactly.

A local date can begin twice across a clock rollback. For a disconnected pay period, the two ordinary period boundary cells are empty and `period_fragments_utc` contains its exact UTC intervals. Likewise a summary or rule covering multiple intervals uses `row_fragments_utc` with empty row boundaries. Each interval uses ISO UTC start and exclusive end separated by a slash. A vertical bar separates intervals. A continuous range keeps the two original boundaries and an empty fragments cell. A point event has a start only. Money and quantities appear once per row, regardless of the number of fragments. PDF headings and component details use the same intervals with local offsets.

## Period reconciliation

PayBook is an append-only stream for one profile. A period is identified by calendar version, local start and currency. Assign one persistent bucket ID when posting the first receipt allocation, adjustment or input for this period. Replay the original ordered events including retired versions. Retrying an identical live event is safe. Repeating an event in an archive, changing its owner or attaching two IDs to the same period fails validation.

PayWorkSource accepts one plan and at most one actual decision per occurrence key. A cancelled or closed occurrence suppresses the whole original plan even after an early finish or a correction. Active work contributes elapsed time and its remaining expected interval. Unlinked future work starts no earlier than the calculation instant. The estimate assumes no further unpaid breaks. Conflicting forecast intervals block the combined figure while preserving the actual result. The caller supplies complete occurrence links and resolves forgotten or unbounded breaks before passing a valid interval.

The calendar owner must choose either the beginning or the end for full-period amounts. Only the rule covering that boundary credits those components. For end credit use the last instant inside the period and post only on reaching its exclusive end. This avoids multiplying a salary across shifts, pages or versions. Fixed units have explicit identities. Production, proportions, eligibility and thresholds belong to a specific period and rate version. The optional paid-time threshold accumulates after removing unpaid rest, resets at the version or period boundary and never counts gaps. A missing future quantity, share or unit count stays unknown while that portion of the period is open.

PayProjection aggregates each version before rounding. The remaining gross is the combined gross less earned gross. This keeps the displayed figures consistent when independently rounding the remainder would introduce a cent. Receipts never alter earnings. The hourly average uses corrected gross and paid time, with no value for zero duration. A work interval before any applicable rate blocks a definitive total. Report each currency separately.

## Editing an existing calendar

The ledger distinguishes a new calendar from a revision to its payment dates by the event and calendar identifiers. Changing a label, date rule or reminder time records another decision against the same calendar. The pay periods, manual inputs, adjustments and receipts retain their identifiers. Changing the zone, period definition or credit boundary creates a separate calendar. Historical calendars with identical terms remain separate. Editing one does not select it for current alerts.

Archived time suppresses derived plans and boundary credits. Recorded attendance and receipts remain available. A missing legacy archive date can make an estimate incomplete. Future rate changes are rechecked in the writer transaction before they take effect.

## Reviewing a new rate

Keep the illustrative example separate from the comparison against actual periods. Compare earned amounts, forecasts and availability against the same ledger revision. A change requires a fresh review. An unavailable amount remains unknown even when the remaining periods are valid.

For a conflict policy that rejects overlapping premiums, compare affected paid intervals and rules with the existing conflict. An already incomplete period must still reject newly conflicting work. A change may narrow an existing conflict without restoring a complete forecast. Report the overlapping rules by name. Keep receipts and previously earned components when reviewing future changes.
