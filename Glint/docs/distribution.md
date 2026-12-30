# Glint for macOS · RC 5 distribution

The public tag `v0.1.0-rc.5` corresponds to version 0.1.0, build 14. Glint targets Apple silicon and macOS 26 or later. See the [installation guide](../../README.en.md), [build instructions](../../BUILDING.md), [automation notes](automation.md) and [credits](../../NOTICE.md).

## Building the release candidate

Run `bash Glint/Tools/release.sh rc` in a clean Git clone. The defaults are `GLINT_VERSION=0.1.0`, `GLINT_BUILD=14` and `GLINT_RC=5`. The script stages an isolated XcodeGen project, builds for arm64 and signs the resulting app ad hoc. It excludes the privileged helper, its launch daemon and the fake data dependency. The app requests Apple Events access for optional document automation. macOS may prompt for permission when you connect an editor.

The app includes the MIT license and attribution for Effi in its signed resources. The script checks the build result, verifies signed contents after extracting the ZIP, and compares the snapshot of build inputs before and after compilation. It does not install Glint, change system permissions or publish to GitHub. Build results, signing overrides and logs should stay local.

To check the published ZIP, download `Glint-0.1.0-rc.5-arm64.zip` and `SHA256SUMS.txt` into the same directory and run the following command there.

```sh
shasum -a 256 -c SHA256SUMS.txt
```

A matching checksum verifies the downloaded bytes against the published digest. The app has no Developer ID signature or Apple notarization. Follow the installation guide only when you trust this source. Keep system-wide security settings enabled.

## Release checks

- Run the [isolated Swift tests](../../BUILDING.md) and the [macOS fixture verifier](../Tools/LiveVerification/README.md) with `--beta-fixtures` in a test environment. Check that the verifier reports fixture cleanup.
- Compare the extracted app's version, build number, release tag and architecture with the intended tag. Verify the CodeResources signature and confirm the helper is absent.
- Use disposable copies to check upgrades and restoring previous versions. Beta 4 and earlier may miss RC tags. Install RC 5 manually. RC 5 can check the public GitHub release list, with a separate option to include prereleases.
- A separately downloaded and quarantined copy on a test Mac is needed to check first launch under Gatekeeper, and to grant and revoke Full Disk Access. Never request these permissions just to verify a checksum.
- Publish the verified ZIP and checksum file as a prerelease. Review the source for credentials and local settings before pushing. After publishing, verify both assets and the tag’s source archive without signing in.

Run `python3 Glint/Tools/check_release.py "$OUT"` with the build output directory. For public candidates, add `--public before-tag` to require successful macOS CI for the same public main commit and an unused tag. The publication script defaults to local checks. Only release maintainers should use its explicit `--publish` option. Repeat `--public published` to verify the release channel, tag, source archive and anonymous downloads.

## Other build modes

Only `local` embeds the optional helper. It requires a matching development identity. The helper verifies the client identifier and signing team. Avoid changing that trust relationship on an installed system.

A future stable build requires a Developer ID Application identity with its private key and a notary profile configured locally. `candidate` and `notarize` are separate release steps. Never include signing credentials or local Keychain settings in a commit. A notarized distribution requires an accepted submission, stapling, ticket validation and Gatekeeper verification on the final download.
