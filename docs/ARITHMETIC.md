# Pay calculation policy

`try PayCalculator(rules).calculate(facts)` evaluates one period, one currency and one set of active rules. It returns an estimate and ordered component lines. The caller selects the period, allocates units, reconciles overlapping work and supplies disjoint paid segments after unpaid breaks. Segment lengths are positive integer milliseconds. The calculator has no dates or storage.

## Bases and order

- All listed bases add together. Hourly pay uses total milliseconds divided by 3,600,000. Piece pay requires an explicit quantity for the chosen unit.
- Full salary and period amounts apply once per evaluation. A proportional amount uses the supplied earned and target values for the selected measure. A share must be between zero and one with a positive target. Time measures require whole milliseconds.
- Each per-unit component counts distinct UUIDs in its selected list. Use a shared UUID for parts of one unit and distinct IDs for separately paid parts. Supply a separate eligible list for a conditional fixed bonus. Allocate full-period amounts and units only once across separate evaluations.
- Premiums match all required marks. An empty set matches all paid segments. Choose stacking, rejection with conflicting IDs, or a complete highest-first order. The winner replaces lower premiums only on matching segments. An hourly percentage uses the named original hourly rate and eligible milliseconds.
- Additions run in listed order using either the rounded base total or gross so far. Deductions follow in listed order using base, gross or the remaining amount. A percentage of 20 means 20%. A negative net is preserved. A negative percentage basis raises an error.

## Precision and missing data

Money encodes a three-letter uppercase currency and plain decimal text with up to 18 whole and 8 fractional digits. One calculation rejects mixed currencies and negative rates. Products use Decimal with a conservative 38-digit precision guard. Exact unsigned 128-bit quotient and remainder determine rounding. Exceeding the numeric bounds raises an error.

Choose 0–8 fractional digits and nearest with ties away from zero, nearest with ties to even, down or up. Each component rounds once after aggregation. Totals sum the rounded lines.

Absent inputs produce incomplete lines and unknown dependent totals. Empty lists and explicit zero are known values. Invalid inputs throw `PayError`.

## Settlement

Call `PaySettlement` with a single reconciled actual estimate and the payments for one profile and currency. Adjustments carry a target period, direction and nonempty explanation. Negative corrected totals are representable. The input screen must show the result and obtain confirmation for credits or refunds exceeding the original amount before storage.

A receipt can be allocated across periods up to its face value. The period balance is corrected net minus the amount allocated to that period. A negative result represents an overpayment. The unallocated total covers the supplied receipts once across all periods. Never add that total across reports.

## Export

`CSVRows` emits comma-separated UTF-8 with CRLF record boundaries. Text and headers are quoted, internal quotes doubled, NUL replaced with the replacement character and a leading apostrophe added for formula-like text. Numeric cells require validated numbers. Use a CSV reader configured for comma delimiters and double quotes. This format is for reports. Use the native archive to preserve original strings exactly.
