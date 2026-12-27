# Structured forms

The forms library covers the schema, validated answers and versioned columns. The Workspace feature uses it for the editor, preview, entry, history and export.

## Input

A mutable `FormDraft` holds fields in display order. Reorder fields and choices by moving existing values, preserving UUIDs. Create fresh identifiers for additions. Reusing a label is allowed for fields. Choice labels must be distinct within a field. A template requires a title and at least one field. There is no fixed field-count limit.

Use `defaults` to seed a fresh form once. Preview and entry creation both use `validatedAnswers`. An absent answer differs from false, zero and optional empty text. Labels, supplied units and required text need a visible base character. Whitespace, controls, invisible formatting and isolated marks cannot satisfy this requirement. Choice comparison ignores padding at the edges and preserves internal joiners and accents. An explicit false answers a required flag. Photo values are attachment UUIDs only.

`FormNumberRule.parse` accepts ASCII digits, one dot or comma, and a leading plus, minus or Unicode minus when enabled. Both signs are forbidden on unsigned fields. Grouping and exponents are rejected. Precision zero requires integer input. Fractional precision is a maximum, including typed trailing zeros. Bounds are inclusive and use the same rule. Spelling retains leading zeros, an explicit sign and fractional zeros. A missing integer part becomes zero. The stored separator is a dot. Display uses a comma in comma-decimal locales. No binary or fixed-precision conversion occurs.

Dates are Gregorian civil dates. Times are wall-clock values to the second. Date-times are absolute whole Unix seconds with a recognized source zone. Numeric GMT and UTC offsets must match Foundation, stay within 18 hours of UTC and use minutes from 00 through 59. A UI converting wall time to an instant must resolve gaps and repeated times explicitly.

## History

Each publication produces an immutable snapshot unless the draft is unchanged. A stale draft cannot save over another version. Archiving disables creation and publication. Copies stay in the same profile and get fresh template, field and choice identifiers. Existing entries retain their original snapshots for reading and editing.

Migration requires an explicit target version of the same template and profile. Every existing answer must retain its field ID, kind and unit and satisfy the target constraints. Number precision and choice lists can change if all retained values still validate. Required additions must be supplied explicitly. No default overwrites or silently replaces an answer.

Open the unchanged saved record and choose the separate transfer action. Review both versions, including renamed options and any incompatible answers. Only empty fields accept input. Changing an input clears confirmation. The transaction verifies the previous record, target version, links and the whole proposed entry. It stores both version identifiers with the new revision. The old event stays in the archive. Other records keep their own versions. A normal edit cannot change the version. Search and display use localized flag labels while CSV retains true and false.

## Export and integration

Each catalog item has a durable UUID. Objects can also carry a user-entered inventory code. It can be reused and does not identify a row for updates or linked history. A record keeps the name, code, UUID and revision selected at entry time. Older entries without a code stay blank even if the object later receives one. Duplicate and historical labels show an ID in the journal. Full labels and ID prefixes of eight or more characters can be searched. Use linked history to select one object across renames. A free-text name remains separate.

CSV includes the snapshotted inventory code in the object_code column and the stable link in object_id. Treat codes as text when opening the file in a spreadsheet, especially when leading zeros matter. Formula protection uses the same escaping as record text.

Build `FormTable` from distinct snapshots for a selected range. It preserves input order and separates revisions even when a field ID survives. Feed one entry at a time. Include journal, profile, template and version identifiers in the common export columns so a row of optional blank answers remains attributable. Treat all returned cells and headings as untrusted text and apply spreadsheet formula protection and CSV escaping downstream. Attachment references require a separate archive.

WorkspaceWriter checks ownership and expected versions before committing. WorkspaceLedger reads each revision, including old field definitions. Attachment writes stage a fresh sanitized photo and a recovery marker before linking the event. An uncommitted entry keeps its files in the current editing session. Full backup includes the referenced images. Journal CSV contains references.

Shift selection and checklist history use pages tied to a profile and revision. A selected shift stays available to its draft outside the recent page. Scheduled starts use the rule's local day and slot identity. A shift and its prompted start share a key. Automatic recovery excludes disabled and archived intervals. Every normal pass can create up to twelve runs. Republishing completes outstanding work under the prior version in the same transaction. Check the native recovery and image paths on both simulators and a device.
