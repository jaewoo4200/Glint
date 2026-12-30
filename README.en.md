# Glint for Mac

[Download Glint 0.1.0 RC 4 for Apple silicon](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-rc.4/Glint-0.1.0-rc.4-arm64.zip) · [한국어](README.md) · [Release notes](https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-rc.4) · [Privacy](PRIVACY.md#english-privacy-notice) · [License](#license)

Glint helps you see what takes up disk space, compare duplicate files and choose what to keep. Review cleanup selections before removing files. File and document automation is optional.

## Install RC 4

> [!IMPORTANT]
> Requires an Apple silicon Mac running macOS 26 or later. This build uses an ad hoc signature. It does not have Developer ID signing or Apple notarization. macOS may block the first launch. Proceed only if you downloaded Glint directly from this repository and trust it.

1. Open **Apple menu → About This Mac** and check the chip and macOS version. Download the Glint ZIP linked above. Use the app ZIP for installation. GitHub’s Source code archives are for [building from source](BUILDING.md).
2. Open **Finder → Downloads** and double-click `Glint-0.1.0-rc.4-arm64.zip` if needed. Drag Glint into **Applications**. **Beta 4 and earlier users should upgrade manually.** The older update checker may miss RC tags. Quit the previous version with **⌘Q** and choose **Replace**. Do not use the uninstall option if you want to keep History. The screenshot shows Beta 1. RC 4 uses a blue display and yellow folder icon.

<img src="screens/install/finder.png" width="850" alt="Glint selected in Downloads, with Applications in the Finder sidebar">

3. Double-click Glint in Applications. If macOS says it cannot verify Glint is free from malware, choose **Done**. If it opens directly, installation is complete.

<img src="screens/install/warning.png" width="260" alt="The verification warning with Done below Move to Trash">

> [!WARNING]
> Stop if macOS says the app is damaged, will harm your computer or contains malware. Do not override that warning. [Read Apple’s guidance](https://support.apple.com/102445).

4. For the verification warning only, open **System Settings → Privacy & Security**, scroll to **Security** and check that the blocked app is Glint.

<img src="screens/install/privacy.png" width="216" alt="Privacy and Security in System Settings">
<img src="screens/install/open-anyway.png" width="485" alt="Open Anyway next to the blocked Glint app">

5. If you trust Glint, choose **Open Anyway**, confirm the app name and approve with your Mac password or Touch ID if asked. You can then open it from Applications. No system-wide changes are needed.

To check the ZIP, save [SHA256SUMS.txt](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-rc.4/SHA256SUMS.txt) beside it. Run `shasum -a 256 -c SHA256SUMS.txt` in that folder before installing. Stop if the check fails.

## Try Glint

- Replay the welcome guide in **Settings → General**. In the language picker choose **English**, **한국어** or **System**, then quit and reopen Glint.
- Start in a separate test account with copies of files. Use **Checkup** to review categories or **Space Map** to inspect large folders.
- Use **Clutter → Duplicates** to choose a copy to keep. Review similar photos individually. They may be different photos.
- Moving files to Trash leaves them on disk. Restore eligible items in **History** before emptying Trash. Permanent deletion and emptying Trash cannot be undone.
- **Cleanup** and **Checkup** show the change in free space on the startup disk. Other apps and macOS may affect this number.
- Use **Settings → General → Check for updates** to check GitHub. Optional daily checks are off by default. Download and install updates manually.

## Changes in RC 4

**Scanning a large folder?** Pause and resume from Checkup or Clutter. Choose **Skip build folders** to omit directories such as `node_modules`, `.build` and `DerivedData`. Repeat scans in the same app session can reuse content hashes for unchanged files.

Open **Automation** from the sidebar. Automatic filing, saving documents, closing idle documents and quitting apps are off by default. Preview moves in a test folder first. Auto-save writes to original files and cannot be undone in Glint.

<p align="center"><img src="screens/rc4-automation-en.png" width="660" alt="RC 4 Automation overview with all automatic actions off"></p>

- **Recovery** · Use Cleanup History to put back eligible installers and cache files sent to Trash from Automation. If Glint closes during file organization, reopen Automation → Organize Files to check recovered moves.
- **Mac Status** · View CPU, memory and disk trends, network transfer rates and battery health when available. Choose the sections to display or start a quick checkup from the menu bar.
- **Storage reports** · History shows monthly and cumulative changes in startup disk free space during Checkup and Cleanup. These can include other apps’ activity. Files still in Trash are shown separately.
- **Distribution** · Browse the [build 13 source and tests](https://github.com/jaewoo4200/Glint/tree/v0.1.0-rc.4/Glint). The app includes the [MIT license](LICENSE) and [Effi attribution](NOTICE.md).

## Storage and cleanup settings

- **Space Map → Growth → Use this scan** saves one local baseline. Rescan the same location with the same access to compare category estimates and direct folders in both top 64 lists. Classifications such as Xcode, Docker, Python, Node.js and AI models are inferred from folder names. New and missing folders affect totals.
- **Settings → General** offers Safe, Standard and Advanced for junk in Checkup and Cleanup. Safe moves files to Trash only. Standard allows permanent removal of selected rebuildable caches. Advanced adds cleanup tools and Trash emptying. New installs start in Safe. Explicit prior opt-ins to immediate cache deletion migrate to Standard.
- Glint protects its last 30 days of Trash moves and blocks Trash emptying if a required monthly log is missing or damaged. This can also happen on fresh installs or at the beginning of a month.
- Review before/after free space, planned files, removals, Trash and exclusions in **Space & cleanup details**. Search History and review the count before restoring all matching items, including collapsed rows.
- Choose whether to include beta releases, preview new release notes and use [previous releases](https://github.com/jaewoo4200/Glint/releases) for manual rollback. Older apps may ignore new preferences.

This release excludes the admin helper, administrator-owned app removal, iCloud Trash, snapshot deletion, forced space recovery and self-removal. Basic scans need no AI key. [Report a problem](https://github.com/jaewoo4200/Glint/issues/new) using a test case with personal details removed. Issues are public.

## License

Glint’s source code and documentation are licensed under the [MIT License](LICENSE), including the [16 files adapted from Effi](NOTICE.md#effi) with the author’s permission.
