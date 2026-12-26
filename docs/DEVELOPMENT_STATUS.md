# Development checkpoint

Foundation in progress. Initial privacy controls at 51f90a7. No gate has passed.

## Review record

- Technical and UI reviewers rejected be0e251. Safety snapshots were inaccessible in the app, oversized writes could break backup, interactive shell previews had no open database, retry showed stale errors and some secret patterns were missed.
- Both reviewers rechecked 552d612. Source fixes verified. Windows Swift Testing 6.3.3 passed 17 tests. Node checks passed for SQLite DDL, rollback, synthetic privacy negatives, history and index. Native gate BLOCKED pending macOS evidence. [Run 51993914831](https://github.com/vhizu/Worktact/actions/runs/51993914831).
- Added diagnostics with a fixed whitelist, a test for interrupted initial migration and a repeatable Windows test command. Windows domain run passed 18 tests. Queue fallback to macOS 15 with Xcode 26.3, retaining iOS 26 deployment and both simulator sizes.
- Real simulator run [be0e251](https://github.com/vhizu/Worktact/actions/runs/51993472093) on Xcode 26.5 had 17 passed and two failures (night boundary assertion and UI navigation). The first profile was saved. Independently reviewed light welcome, editor with keyboard and Today screenshots. UI-F05 found a truncated editor title. UI-F06 flagged weak navigation cues. Addressed in 3b83897, awaiting new screenshots.
- [362f70f](https://github.com/vhizu/Worktact/actions/runs/51994350410) built the simulator app with Xcode 26.3. Test target compilation stopped at throwing calls in migration assertions. Fixed in da16e8b. Runs 51993914831 and 51995361693 failed to acquire hosted ARM runners. Switched to standard macOS 15 Intel for the next candidate, still targeting iPhoneOS arm64.
- Independent technical review at c4cd36c reproduced 30 Swift domain tests and the privacy and SQL checks. C-REST-01 duplicate decoding addressed in 175fbff. Local Windows domain run through 692cd3c passed 35 tests in six suites. Calendar and break calculations are pure and separate from persistence and presentation. No automatic work history or payments are created.
- Next verify GRDB migrations and restore, UI scenarios and synthetic images at both sizes, appearance, accessibility and unsigned bundle inspection. Re-review the resulting SHA. No device signing or cloud validation yet.

## Stage order

1. Foundation owns profile identity, preferences, schema migrations and backup, application shell and design tokens. Validate open, restart, archiving, rollback, module visibility, Dynamic Type and themes.
2. Core follows Foundation. Resolve bounded local calendar ranges into distinct occurrences and separate actual intervals. Exercise DST, split and long shifts, overrides, opt-in catch-up and break accounting.
3. Finance depends on accepted facts. Validate exact Decimal components, version boundaries, pay periods, forecasts, payments and exports.
4. Workspace depends on stable profile and fact identifiers. Exercise immutable template versions, typed values, local numbers, attachments and repeated checklists.
5. Integration adds external surfaces, system services, full archives and conflict-aware optional sync. Physical capabilities require separate evidence.
6. QA runs cross-feature, accessibility, performance and migration regression. No automatic release.

## Boundaries

The app owns composition and navigation. SwiftUI observes presentation state. Domain value types and use cases do not import UI or SQL. A serialized repository owns migrations and transaction boundaries. Profiles have stable UUIDs. Selection and default profile are separate foreign keys. Modules and card order remain independent of work history. Use optimistic revision checks for drafts. Store actual time as instants, repeating plans as calendar days and wall times in a stable work zone. Never derive elapsed work from tick counts.
