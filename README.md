# Worktact

Native, local-first work tracking for iPhone, in development. See [development status](docs/DEVELOPMENT_STATUS.md). No account, signing credentials or network access required at runtime.

## Build

Use Xcode 26.5, XcodeGen 2.49.1 and Node 22 or newer. Run `xcodegen generate`, open Worktact.xcodeproj, select the Worktact scheme and an iOS 26 iPhone simulator, then run or test. GRDB.swift 7.12.1 is pinned by revision. The project is generated locally. Only synthetic data may be used in tests.

## Publication

After reviewing the hooks, set `git config --local core.hooksPath .githooks`. Configure the project account nickname and verified GitHub noreply address locally and set worktact.publicAuthor locally to that same address. Never commit local configuration. Only maintainer main pushes to the project origin are enabled. Review paths and staged diff, run `node scripts/privacy-test.mjs` and `node scripts/privacy.mjs staged`, then inspect every outgoing commit and run `node scripts/privacy.mjs history "$(git rev-parse HEAD)"` before push. Stop on uncertainty. Pattern checks cannot identify all private information.

No license has been selected.
