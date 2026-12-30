## Helper-free betas

Use `--beta-fixtures` in place of `--run-fixtures` below with a separate build directory and new JSON output. This skips reading the existing Trash inventory, privilege/helper tests and Bluetooth. It needs no signing identity or installed helper. It creates its own temporary files and test applications, moves only those fixtures through the real Trash, reads receipts from a fresh engine, manages its own temporary LaunchAgent and inserted login entry, then cleans them up. It never authorizes a permission prompt. Use an isolated test Mac for whole-account or cloud tests.

# Disposable real-machine verification

This opt-in executable links the production `GlintCore` and `GlintHelperKit`. It does not use FakeWorld or change production code. It is separate from `swift test`: it deliberately uses the real macOS Trash, NSWorkspace, process APIs, launchd and the already registered XPC helper.

## Scope

- Creates a fresh `/private/tmp/GlintLive-<UUID>` with exclusive `mkdir`, fixture home, cache, audit log, LaunchAgent plist and child executables.
- Bootstraps only `net.glintfixture.<UUID>` in the current user's GUI domain, with its plist and executable inside that temporary directory. Disables, enables, removes and restores that plist through `LoginItemsEngine`.
- Starts only copied fixture processes/apps. The CPU worker exits after 30 seconds, accessory apps after 30 seconds, and the agent after 90 seconds even if the verifier stops. Only their returned PIDs or exact bundle paths are terminated.
- Permanently removes generated data, verifies a separate symlink sentinel, checks stale-inode refusal, then moves one generated file through the real Trash and restores it through `DisposalEngine.putBack`.
- Measures a generated Trash directory containing a hard link. Reads the real Trash's aggregate permission/result without recording personal filenames.
- If the existing helper answers, creates one `/Library/Caches/net.glintfixture.<UUID>` and tests a wrong-inode refusal and a valid removal. This entry is **user owned**; it does not establish that a root-owned cache was removed.
- The helper's `/Applications/GlintVerification-<UUID>.app` Trash test restores through **helper protocol 3**, including without FDA. The wrong-inode restore must be refused and the original owner preserved. The test bundle is user owned, not a root-owned uninstall fixture.
- Inserts one new classic login item pointing only at a generated temporary app. After the app moves to Trash, the production uninstall login-item step unregisters that entry; the app is restored. The verifier retains the exact inserted item reference for cleanup even when an assertion fails. Existing login items are never removed.
- Reads Bluetooth devices only when authorization is already `.allowedAlways`; never prompts for or changes permission.
- Cleans up exact created paths and returned Trash inodes, checks that its own job and processes are gone, and writes a new JSON report. A failure leaves its unique paths in the output for inspection; it never empties Trash or silently deletes an item it cannot restore.

It never registers/unregisters the Glint helper, enables FDA/Bluetooth, scans personal file content, flushes DNS, reindexes Spotlight, deletes snapshots, or starts purgeable recovery. No `sudo` is needed. A non-admin account may be unable to create the optional system-location fixtures.

## Run

From the repository root, build with the same Xcode toolchain as Glint:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  swift build --package-path Glint/Tools/LiveVerification
```

The helper accepts only the app's existing development-team signature and identifier. Sign the verifier with the **same local development identity** configured in `Glint/Signing.local.xcconfig`; do not change the daemon's requirement. Set `GLINT_SIGNING_IDENTITY` to that identity before the following commands. This does not install the verifier as the app.

```sh
GLINT_VERIFY_BIN="$PWD/Glint/Tools/LiveVerification/.build/out/Products/Debug"
codesign --force --sign "$GLINT_SIGNING_IDENTITY" \
  --identifier com.jaewoolee.Glint --options runtime \
  "$GLINT_VERIFY_BIN/glint-live-verify"
codesign --verify --strict "$GLINT_VERIFY_BIN/glint-live-verify"

"$GLINT_VERIFY_BIN/glint-live-verify" --run-fixtures \
  "$GLINT_VERIFY_BIN/GlintFixtureChild" \
  "$PWD/Glint/docs/live-verification-new-run.json"
```

The binary paths above are those produced by this Mac's SwiftPM/Xcode build backend. Use the actual build output location if another toolchain differs. The report must not already exist. `PASS` means the real operation and its assertions completed; `LIMITED` means a prerequisite was unavailable, not a pass. Any `FAIL` makes the verifier exit nonzero.

The CLI's TCC attribution may differ from launching the Glint app in Finder. Its permission result is evidence for this execution context, not proof of the app bundle's permission state.

## RC 5 build 14

All 11 checks in the helper-free fixture run passed, including real Trash moves, a fresh JSONL reader, restoring a generated installer through the automation receipt, verifying its identity and content, and fixture cleanup. The automation check uses the item URL returned by macOS without opening the Trash directory. Tests of granted and revoked file access use a synthetic directory. The CLI does not establish Finder launch permissions or test user documents in real editors.
