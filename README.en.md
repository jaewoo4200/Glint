# Glint for Mac

[Download Glint 0.1.0 RC 5 for Apple silicon](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-rc.5/Glint-0.1.0-rc.5-arm64.zip) · [한국어](README.md) · [Release notes](https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-rc.5) · [Privacy](PRIVACY.md#english-privacy-notice) · [License](#license)

Glint helps you see what takes up disk space, compare duplicate files and choose what to keep. Review cleanup selections before removing files. File and document automation is optional.

## Install RC 5 (build 14)

> [!IMPORTANT]
> Requires an Apple silicon Mac running macOS 26 or later. This build uses an ad hoc signature. It does not have Developer ID signing or Apple notarization. macOS may block the first launch. Proceed only if you downloaded Glint directly from this repository and trust it.

1. Open **Apple menu → About This Mac** and check the chip and macOS version. Download the Glint ZIP linked above. Use the app ZIP for installation. GitHub’s Source code archives are for [building from source](BUILDING.md).
2. Open **Finder → Downloads** and double-click `Glint-0.1.0-rc.5-arm64.zip` if needed. Drag Glint into **Applications**. **Beta 4 and earlier users should upgrade manually.** The older update checker may miss RC tags. Quit the previous version with **⌘Q** and choose **Replace**. Do not use the uninstall option if you want to keep History. The screenshot shows Beta 1. RC 5 uses a blue display and yellow folder icon.

<img src="screens/install/finder.png" width="850" alt="Glint selected in Downloads, with Applications in the Finder sidebar">

3. Double-click Glint in Applications. If macOS says it cannot verify Glint is free from malware, choose **Done**. If it opens directly, installation is complete.

<img src="screens/install/warning.png" width="260" alt="The verification warning with Done below Move to Trash">

> [!WARNING]
> Stop if macOS says the app is damaged, will harm your computer or contains malware. Do not override that warning. [Read Apple’s guidance](https://support.apple.com/102445).

4. For the verification warning only, open **System Settings → Privacy & Security**, scroll to **Security** and check that the blocked app is Glint.

<img src="screens/install/privacy.png" width="216" alt="Privacy and Security in System Settings">
<img src="screens/install/open-anyway.png" width="485" alt="Open Anyway next to the blocked Glint app">

5. If you trust Glint, choose **Open Anyway**, confirm the app name and approve with your Mac password or Touch ID if asked. You can then open it from Applications. No system-wide changes are needed.

To check the ZIP, save [SHA256SUMS.txt](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-rc.5/SHA256SUMS.txt) beside it. Run `shasum -a 256 -c SHA256SUMS.txt` in that folder before installing. Stop if the check fails.

## Try Glint

- Replay the welcome guide in **Settings → General**. In the language picker choose **English**, **한국어** or **System**, then quit and reopen Glint.
- Start in a separate test account with copies of files. Use **Checkup** to review categories or **Space Map** to inspect large folders.
- Use **Clutter → Duplicates** to choose a copy to keep. Review similar photos individually. They may be different photos.
- Moving files to Trash leaves them on disk. Restore eligible items in **History** before emptying Trash. Permanent deletion and emptying Trash cannot be undone.
- **Cleanup** and **Checkup** show the change in free space on the startup disk. Other apps and macOS may affect this number.
- Use **Settings → General → Check for updates** to check GitHub. Optional daily checks are off by default. Download and install updates manually.

## Changes in RC 5

**Upgrading from RC 4?** Your editor connections start in read-only mode. Check each connection under **Automation** before enabling experimental controls. Saving a document changes its original file. Glint cannot undo the save.

- **Copies and coverage** · Glint checks the copy you chose to keep before moving duplicates to Trash. It skips a group if it cannot verify a remaining copy. Checkup and Clutter flag locations they could not read. Review similar photos individually.
- **File organization** · Pick one of the last 20 batches and retry a single file. If an interrupted move cannot be verified, automatic filing stops so you can review both locations.
- **Large scans** · Unchanged files can reuse local hashes after you reopen Glint. Pause a scan or skip build folders such as `node_modules`. The time estimate excludes pauses and appears only when enough data is available.
- **Sharing** · Turn on screen sharing mode in Settings before presenting. You can also hide scan paths or History separately. Check the diagnostic summary before posting a public issue. Review AI questions for sensitive information before sending.
- **Mac Status** · Sampling pauses while the panel is hidden. Glint rechecks its position and visibility after display changes and sleep.

[Build 14 source](https://github.com/jaewoo4200/Glint/tree/v0.1.0-rc.5/Glint) · [Build and test](BUILDING.md) · [RC 5 notes](Glint/docs/rc5.md) · [Effi attribution](NOTICE.md)

The example below shows the RC 4 Automation overview. Controls may differ in RC 5.

<p align="center"><img src="screens/rc4-automation-en.png" width="660" alt="RC 4 Automation overview with all automatic actions off"></p>

## Storage and cleanup settings

- **Space Map → Growth → Use this scan** saves one local baseline. Rescan the same location with the same access to compare category estimates and direct folders in both top 64 lists. Classifications such as Xcode, Docker, Python, Node.js and AI models are inferred from folder names. New and missing folders affect totals.
- **Settings → General** offers Safe, Standard and Advanced for junk in Checkup and Cleanup. Safe moves files to Trash only. Standard allows permanent removal of selected rebuildable caches. Advanced adds cleanup tools and Trash emptying. New installs start in Safe. Explicit prior opt-ins to immediate cache deletion migrate to Standard.
- Glint protects its last 30 days of Trash moves and blocks Trash emptying if a required monthly log is missing or damaged. This can also happen on fresh installs or at the beginning of a month.
- Review before/after free space, planned files, removals, Trash and exclusions in **Space & cleanup details**. Search History and review the count before restoring all matching items, including collapsed rows.
- Choose whether to include beta releases, preview new release notes and use [previous releases](https://github.com/jaewoo4200/Glint/releases) for manual rollback. Older apps may ignore new preferences.

This release excludes the admin helper, administrator-owned app removal, iCloud Trash, snapshot deletion, forced space recovery and self-removal. Basic scans need no AI key. [Report a problem](https://github.com/jaewoo4200/Glint/issues/new?template=bug_report.yml) using a test case with personal details removed. Issues are public.

## License

Glint’s source code and documentation are licensed under the [MIT License](LICENSE), including the [16 files adapted from Effi](NOTICE.md#effi) with the author’s permission.
