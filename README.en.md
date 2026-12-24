# Glint for Mac

[Download Glint 0.1.0 Beta 3 for Apple silicon](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.3/Glint-0.1.0-beta.3-arm64.zip) · [한국어](README.md) · [Release notes](https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-beta.3) · [Privacy](PRIVACY.md#english-privacy-notice)

Glint helps you see what takes up disk space, compare duplicate files and choose what to keep. You review changes before anything is removed.

## Install the beta

> [!IMPORTANT]
> Requires an Apple silicon Mac running macOS 26 or later. This build uses an ad hoc signature. It does not have Developer ID signing or Apple notarization. macOS may block the first launch. Proceed only if you downloaded Glint directly from this repository and trust it.

1. Open **Apple menu → About This Mac** and check the chip and macOS version. Download the Glint ZIP linked above. The automatic Source code archives contain only guides and example images.
2. Open **Finder → Downloads** and double-click `Glint-0.1.0-beta.3-arm64.zip` if needed. Drag Glint into **Applications**. If upgrading, quit the previous version with **⌘Q** and choose **Replace**. Do not use the uninstall option if you want to keep History. The screenshot shows the first beta as an example.

<img src="screens/install/finder.png" width="850" alt="Glint selected in Downloads, with Applications in the Finder sidebar">

3. Double-click Glint in Applications. If macOS says it cannot verify Glint is free from malware, choose **Done**. If it opens directly, installation is complete.

<img src="screens/install/warning.png" width="260" alt="The verification warning with Done below Move to Trash">

> [!WARNING]
> Stop if macOS says the app is damaged, will harm your computer or contains malware. Do not override that warning. [Read Apple’s guidance](https://support.apple.com/102445).

4. For the verification warning only, open **System Settings → Privacy & Security**, scroll to **Security** and check that the blocked app is Glint.

<img src="screens/install/privacy.png" width="216" alt="Privacy and Security in System Settings">
<img src="screens/install/open-anyway.png" width="485" alt="Open Anyway next to the blocked Glint app">

5. If you trust Glint, choose **Open Anyway**, confirm the app name and approve with your Mac password or Touch ID if asked. You can then open it from Applications. No system-wide changes are needed.

## Try Glint

- Replay the welcome guide in **Settings → General**. In the language picker choose **English**, **한국어** or **System**, then quit and reopen Glint.
- Start in a separate test account with copies of files. Use **Checkup** to review categories or **Space Map** to inspect large folders.
- Use **Clutter → Duplicates** to choose a copy to keep. Review similar photos individually. They may be different photos.
- Moving files to Trash leaves them on disk. Restore eligible items in **History** before emptying Trash. Permanent deletion and emptying Trash cannot be undone.
- **Cleanup** and **Checkup** show the change in free space on the startup disk. Other apps and macOS may affect this number.
- Use **Settings → General → Check for updates** to check GitHub. Optional daily checks are off by default. Download and install updates manually.

This beta omits the administrator helper. Some privileged actions are unavailable. Basic scans need no AI key. [Report a problem](https://github.com/jaewoo4200/Glint/issues/new) using a test case with personal details removed. Issues are public.
