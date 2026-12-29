# Worktact

Native, local-first work tracking for iPhone, in development. See [development status](docs/DEVELOPMENT_STATUS.md). No account, signing credentials or network access required at runtime.

## Build

Use Xcode 26.3, XcodeGen 2.49.1 and Node 22.13 or newer. Run `xcodegen generate`, open Worktact.xcodeproj, select the Worktact scheme and an iOS 26 iPhone simulator, then run or test. GRDB.swift 7.12.1 is pinned by revision. The project is generated locally. Only synthetic data may be used in tests.

Run `node scripts/schema-test.mjs` for an independent SQLite check. CI runs `bash scripts/build.sh generate`, then independent `bash scripts/build.sh device` and `bash scripts/build.sh test` checks. The device step requires a numeric GITHUB_RUN_NUMBER and builds an unsigned arm64 IPA for local signing. A development artifact can exist before the tests finish. Check the run conclusion and review status before use. The unsigned file cannot be installed directly.

For a supplemental Windows domain run, set WORKTACT_SWIFT to the Swift 6.3.3 toolchain root containing Toolchains and Platforms, with runtime DLLs on PATH. Run `node scripts/domain-tests.mjs`. It parses the Swift sources and compiles and runs the domain suites. Storage, migration and UI tests require the Xcode scheme.

## Local data

More → Backups exports profiles, settings and card layout. When tracking records exist, format 2 also carries policy versions, shift types, schedules, exceptions, actual shifts, breaks and event history. Profile-only files still use format 1. Keep exports in trusted storage outside the app. The integrity digest detects corruption. Anyone with the file can read its contents.

The profile block and each logical tracking record have a 16 MiB limit. The whole file has a 2 GiB limit. Writes reserve space for future backup metadata. Preview reproduces a launch on an isolated database. After confirmation, restore replaces all local records and keeps a protective copy of the previous state. Restoring a profile-only file also removes current tracking history. Use the safety copy on the same screen to undo a replacement. Up to seven automatic snapshots are retained, taken on activation or opening Backups at least 24 hours apart. If the device clock moves back, dates more than a minute ahead no longer postpone the next automatic copy. A verified new copy keeps the six newest prior automatic copies, preferring plausible dates over future ones. Safety copies and manually exported files are excluded from rotation. Deleting the app may remove all on-device copies.

Calendar policy uses a fixed work zone, Gregorian civil days and half-open absolute intervals. A skipped day or wall time is rejected. Repeated wall times resolve to the earlier instant with the later one carried separately for warnings. Elapsed duration follows actual instants.

See [Core behaviour and checks](docs/CORE.md) for schedule changes, manual timing, consent, reports and test coverage. See [local signing](docs/LOCAL_IPHONE.md) before evaluating an unsigned build.

## Publication

After reviewing the hooks, set `git config --local core.hooksPath .githooks`. Configure the project account nickname and verified GitHub noreply address locally and set worktact.publicAuthor locally to that same address. Never commit local configuration. Only maintainer main pushes to the project origin are enabled. Review paths and staged diff, run `node scripts/privacy-test.mjs` and `node scripts/privacy.mjs staged`, then inspect every outgoing commit and run `node scripts/privacy.mjs history "$(git rev-parse HEAD)"` before push. Stop on uncertainty. Pattern checks cannot identify all private information.

No license has been selected.
