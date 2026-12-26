# Development checkpoint

Foundation in progress. Initial privacy controls at 51f90a7. No gate has passed. Next evidence required is an iOS simulator run, storage and lifecycle tests, reviewed synthetic screenshots and independent technical and interface audits on the same revision.

1. Foundation owns profile identity, preferences, schema migrations and backup, application shell and design tokens. Validate open, restart, archiving, rollback, module visibility, Dynamic Type and themes.
2. Core follows Foundation. Resolve bounded local calendar ranges into distinct occurrences and separate actual intervals. Exercise DST, split and long shifts, overrides, opt-in catch-up and break accounting.
3. Finance depends on accepted facts. Validate exact Decimal components, version boundaries, pay periods, forecasts, payments and exports.
4. Workspace depends on stable profile and fact identifiers. Exercise immutable template versions, typed values, local numbers, attachments and repeated checklists.
5. Integration adds external surfaces, system services, full archives and conflict-aware optional sync. Physical capabilities require separate evidence.
6. QA runs cross-feature, accessibility, performance and migration regression. No automatic release.

## Boundaries

The app owns composition and navigation. SwiftUI observes presentation state. Domain value types and use cases do not import UI or SQL. A serialized repository owns migrations and transaction boundaries. Profiles have stable UUIDs. Selection and default profile are separate foreign keys. Modules and card order remain independent of work history. Use optimistic revision checks for drafts. Store actual time as instants, repeating plans as calendar days and wall times in a stable work zone. Never derive elapsed work from tick counts.
