# Local iPhone development test

The Actions artifact Worktact-unsigned contains Worktact.ipa and SHA256SUMS. It is an unsigned development build for iPhoneOS arm64, iOS 26.0 or newer. It needs local signing before installation. Match the workflow commit and build number against the checkpoint before testing. Use Get-FileHash -Algorithm SHA256 on Windows to verify the archive.

## Signing and installation

1. Export a Worktact backup to trusted storage before any update. Keep the current installation. A change of signing team, application identifier or removal of the app may lose access to its container.
2. In a trusted local environment, use your own Apple development identity, device registration and a compatible provisioning profile. Keep all account details and signing files local. Preserve the bundle identifier app.worktact.local and the same signing team across updates when possible.
3. With a compatible authorized local signing utility, sign the verified app bundle with that profile and install the resulting development build on the registered iPhone. Confirm device trust and enable Developer Mode if required by iOS. Do not upload the app or credentials to a signing website.
4. An alternative on a Mac is to generate the Xcode project at the same revision, select a local development team and the connected device, and run the Worktact scheme. This builds a new signed app from source. The LocalIPA configuration deliberately produces unsigned output.
5. Free Personal Team provisioning expires after seven days. Renew provisioning locally and install an update with the same identity before expiry. Check [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account/) before testing.

## Physical checks for Foundation

- Launch offline, create two synthetic profiles, choose the default, quit and relaunch.
- Toggle all optional sections, reorder cards, change appearance and check the large text layout and VoiceOver.
- Archive and unarchive a profile. Verify settings remain available after restart.
- Export, preview, cancel and confirm a restore using synthetic data. Check recovery through the local safety snapshot.
- Check persistence after updating with the same team and identifier.

Build 8 is the accepted Foundation candidate with local profiles, configuration, navigation and basic backup. The build has no extensions, cloud containers, shared groups or other privileged capabilities. App Store distribution, physical installation, re-signing, entitlements and upgrade continuity have not been validated.

## Physical checks for Core candidates

- Keep the device offline. Start a manual shift, start a break, force quit, relaunch and verify both elapsed times. Finish, open history, correct a boundary and compare the period totals.
- Enable Schedule. Save a two-part shift, choose a future version and check a cross-midnight transition. Verify automatic tracking starts only after consent. Cancel a historical preview and check that the database stays unchanged.
- Test both denied and granted notification access on synthetic profiles. Change a deadline, disable Schedule and check for obsolete reminders. Reopen after a clock or device zone change.
- Export a backup with tracking records. Preview it in a fresh local installation on a test device, verify counts and restore. Check the pre-restore safety copy. Never collect device logs, backups, provisioning data or real user screenshots in the repository.
