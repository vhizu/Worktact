# Core behaviour and checks

## First use

Create a profile in Today. It owns a work time zone, independent of the phone's display zone. Optional modules start disabled. A manual shift needs no schedule. The initial break type is editable, unpaid, counts toward a configured limit and has no target or limit by default. Hiding a card preserves the records. With several simultaneous shifts, select one explicitly before acting on it.

Open shift history from Today or a profile to inspect earlier months. Archived work is read-only. The work zone stays fixed while a schedule, exception or active shift depends on it.

## Schedule and consent

A slot belongs to one civil day of a cycle, Monday-first week or manual list. Each period in it has its own identity. The new type editor suggests 08–12 and adding another period suggests 16–20. Presets and user edits take effect only after review and saving. A later version preserves earlier work. Extra shifts have independent identities.

The visual review shows 14 days around the effective boundary. A moved version also checks the intervening pages. Conflicts use actual half-open spans, including overnight tails. A further search checks known manual dates and extra shifts. For competing repeating plans it searches at least 400 days and one traversal of each cycle, stopping at the next version or a conflict. Long combined cycles or future changes in time-zone rules can reveal later conflicts. The calendar checks the displayed range afresh.

The cycle anchor sets repetition. Automatic attendance has a separate start decision. Historical review pages contain up to 28 elapsed days of starts in the profile zone. Selection is empty initially. Only explicitly selected missing occurrences are imported. Confirmation rechecks their definitions and writes them with consent in one transaction. An overlap or stale draft rolls back the operation. Disabling Schedule revokes consent. Enabling it again leaves earlier gaps untouched until reviewed.

Automatic tracking reconstructs planned work on activation. It cannot establish physical attendance. Use the correction controls for actual times. Notifications are optional. Grant access from their settings. The app reconciles up to 60 pending requests, accounting for other pending notifications. Delivery depends on the system.

## Reports

Select a profile, first day and last day. Each page clips elapsed time at its boundaries. Only starts within the requested range count as new shifts. Work excludes recorded rest. An unresolved break keeps derived work totals unavailable. Night boundaries are user-selected. A day off has no overlapping plan. Time outside the plan is descriptive, with no legal classification.

## Verification

| Area | Reproduction |
| --- | --- |
| Resolver and edits | PlanTests, ScheduleDraftTests, NextPlanTests and PlanSummaryTests |
| Corrections and consent | AttendanceTests, ShiftDraftTests and TrackingStoreTests |
| Timers and rest | ShiftOverviewTests, RestTests and TrackingReminderTests |
| Period aggregation | WorkSummaryTests and PeriodReportTests |
| Recovery | ArchiveFrameTests, WorkArchiveTests, StorageTests, MigrationTests and TrackingStoreTests |
| Query plans | `node scripts/tracking-schema-test.mjs` with 60,000 synthetic records |
| Native controls | FoundationUITests on iPhone 16 Pro and SE 3 with the accessibility text size on SE |

Windows checks supplement the Xcode suite. Consult the [checkpoint](DEVELOPMENT_STATUS.md) for accepted revisions and open findings. A device build by itself establishes neither a passing simulator run nor a physical installation.
