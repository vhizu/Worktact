# Development checkpoint

Foundation in progress. Initial privacy controls at 51f90a7. No gate has passed.

## Review record

- Technical and UI reviewers rejected be0e251. Safety snapshots were inaccessible in the app, oversized writes could break backup, interactive shell previews had no open database, retry showed stale errors and some secret patterns were missed.
- Both reviewers rechecked 552d612. Source fixes verified. Windows Swift Testing 6.3.3 passed 17 tests. Node checks passed for SQLite DDL, rollback, synthetic privacy negatives, history and index. Native gate BLOCKED pending macOS evidence. [Run 51993914831](https://github.com/vhizu/Worktact/actions/runs/51993914831).
- Added diagnostics with a fixed whitelist, a test for interrupted initial migration and a repeatable Windows test command. Windows domain run passed 18 tests. Queue fallback to macOS 15 with Xcode 26.3, retaining iOS 26 deployment and both simulator sizes.
- Next verify the actual GRDB migration and restore tests, UI scenarios and synthetic images at both sizes, appearance, accessibility and unsigned bundle inspection. Re-review the resulting SHA. No device signing or cloud validation yet.

## Stage order

1. Foundation owns profile identity, preferences, schema migrations and backup, application shell and design tokens. Validate open, restart, archiving, rollback, module visibility, Dynamic Type and themes.
2. Core follows Foundation. Resolve bounded local calendar ranges into distinct occurrences and separate actual intervals. Exercise DST, split and long shifts, overrides, opt-in catch-up and break accounting.
3. Finance depends on accepted facts. Validate exact Decimal components, version boundaries, pay periods, forecasts, payments and exports.
4. Workspace depends on stable profile and fact identifiers. Exercise immutable template versions, typed values, local numbers, attachments and repeated checklists.
5. Integration adds external surfaces, system services, full archives and conflict-aware optional sync. Physical capabilities require separate evidence.
6. QA runs cross-feature, accessibility, performance and migration regression. No automatic release.

## Boundaries

The app owns composition and navigation. SwiftUI observes presentation state. Domain value types and use cases do not import UI or SQL. A serialized repository owns migrations and transaction boundaries. Profiles have stable UUIDs. Selection and default profile are separate foreign keys. Modules and card order remain independent of work history. Use optimistic revision checks for drafts. Store actual time as instants, repeating plans as calendar days and wall times in a stable work zone. Never derive elapsed work from tick counts.
