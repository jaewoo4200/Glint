#!/bin/bash
# Direct distribution for Apple silicon, macOS 26+. No account/provisioning changes.
# beta/rc: ad hoc, helper-free public prerelease. Never submits anything to Apple.
# local: local Release test build; candidate: Developer ID build awaiting notarization.
# notarize DIR: explicitly uploads that candidate to Apple's notary service, staples and verifies it.
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
GLINT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TEAM=VJVTG9T37N # Must agree with GlintHelper.teamID and its XPC client requirement.
MODE="${1:-}"
die() { echo "release.sh: $*" >&2; exit 1; }

NOTICES="$GLINT_DIR"
if [[ ! -f "$NOTICES/LICENSE" ]]; then NOTICES="$GLINT_DIR/.."; fi
for file in LICENSE NOTICE.md; do
  [[ -s "$NOTICES/$file" && ! -L "$NOTICES/$file" ]] || die "missing license file $file"
done
grep -Fq 'MIT License' "$NOTICES/LICENSE" && grep -Fq 'skjing123-sketch' "$NOTICES/LICENSE" || die "missing MIT or Effi attribution"

verify_signature() {
  local app="$1" binary info
  codesign --verify --deep --strict "$app"
  for file in LICENSE NOTICE.md; do
    cmp "$NOTICES/$file" "$app/Contents/Resources/$file" || die "incorrect license file $file"
  done
  local release_tag
  release_tag="$(plutil -extract GlintReleaseTag raw "$app/Contents/Info.plist")"
  if [[ "$MODE" == notarize ]]; then
    [[ "$release_tag" == "v$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" ]] || die "invalid stable tag"
  else
    [[ "$release_tag" == "$TAG" ]] || die "version channel mismatch"
  fi
  python3 "$GLINT_DIR/Tools/release_metadata.py" check-paths "$app" "$MODE"
  local binaries=("$app")
  if [[ "$MODE" == local ]]; then binaries+=("$app/Contents/MacOS/GlintHelper"); fi
  for binary in "${binaries[@]}"; do
    info="$(codesign -dvv "$binary" 2>&1)"
    if [[ "$MODE" == beta || "$MODE" == rc ]]; then
      [[ "$info" == *"Signature=adhoc"* ]] || die "expected ad-hoc signature"
    else
      [[ "$info" == *"TeamIdentifier=$TEAM"* ]] || die "wrong signing team: $binary"
    fi
    [[ "$info" == *"runtime"* ]] || die "hardened runtime missing: $binary"
    codesign -d --entitlements :- "$binary" 2>/dev/null | python3 -c '
import plistlib,sys
data=sys.stdin.buffer.read()
p=plistlib.loads(data) if data else {}
assert not p.get("com.apple.security.get-task-allow", False), "debugger entitlement in app/helper Release"
'
    if [[ "$MODE" != local && "$MODE" != beta && "$MODE" != rc ]]; then
      [[ "$info" == *"Authority=Developer ID Application:"* ]] || die "Developer ID Application signature required"
      [[ "$info" == *"Timestamp="* ]] || die "secure timestamp missing"
    fi
  done
  codesign -d --entitlements :- "$app" 2>/dev/null | python3 -c '
import plistlib,sys
data=sys.stdin.buffer.read()
p=plistlib.loads(data) if data else {}
assert not p.get("com.apple.security.get-task-allow", False), "debugger entitlement in Release"
assert p.get("com.apple.security.automation.apple-events") is True, "missing document automation entitlement"
' "$MODE"
}

# Test what a recipient extracts. The checksum file is the only companion asset for the ZIP.
verify_archive() (
  local archive="$1" unpacked
  unpacked="$(mktemp -d "$OUT/verify.XXXXXXXX")"
  trap 'rm -rf -- "$unpacked"' EXIT
  ditto -x -k "$OUT/$archive" "$unpacked"
  diff -qr "$OUT/Glint.app" "$unpacked/Glint.app"
  verify_signature "$unpacked/Glint.app"
  if [[ "$MODE" == notarize ]]; then
    xcrun stapler validate "$unpacked/Glint.app"
    spctl --assess --type execute -vv "$unpacked/Glint.app" > "$OUT/gatekeeper-extracted.txt" 2>&1
  fi
  cd "$OUT"
  shasum -a 256 "$archive" > SHA256SUMS.txt
  shasum -a 256 -c SHA256SUMS.txt
)

if [[ "$MODE" == notarize ]]; then
  [[ $# == 2 && -d "$2" ]] || die "usage: Tools/release.sh notarize CANDIDATE_DIR"
  : "${GLINT_NOTARY_PROFILE:?Set GLINT_NOTARY_PROFILE to your existing notarytool keychain profile}"
  OUT="$(cd "$2" && pwd -P)"
  [[ -f "$OUT/manifest.json" && -f "$OUT/candidate.zip" ]] || die "not a prepared candidate"
  python3 "$GLINT_DIR/Tools/release_metadata.py" validate-candidate "$OUT"
  verify_signature "$OUT/Glint.app"
  # Submit a fresh archive of the verified app, rather than trusting a possibly replaced upload ZIP.
  UPLOAD="$OUT/notary-upload-$(date +%Y%m%d-%H%M%S).zip"
  [[ ! -e "$UPLOAD" ]] || die "upload path already exists"
  ditto -c -k --sequesterRsrc --keepParent "$OUT/Glint.app" "$UPLOAD"
  xcrun notarytool submit "$UPLOAD" --keychain-profile "$GLINT_NOTARY_PROFILE" --wait --output-format json > "$OUT/notary-result.json"
  python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r.get("status")=="Accepted", r' "$OUT/notary-result.json"
  xcrun stapler staple "$OUT/Glint.app"
  xcrun stapler validate "$OUT/Glint.app"
  verify_signature "$OUT/Glint.app"
  spctl --assess --type execute -vv "$OUT/Glint.app" > "$OUT/gatekeeper.txt" 2>&1
  ZIP="$(python3 "$GLINT_DIR/Tools/release_metadata.py" stable-name "$OUT")"
  [[ ! -e "$OUT/$ZIP" ]] || die "final ZIP already exists; do not overwrite a published artifact"
  ditto -c -k --sequesterRsrc --keepParent "$OUT/Glint.app" "$OUT/$ZIP"
  verify_archive "$ZIP"
  python3 "$GLINT_DIR/Tools/release_metadata.py" notarized "$OUT"
  echo "Verified notarized package: $OUT/$ZIP"
  exit 0
fi

[[ "$MODE" == beta || "$MODE" == rc || "$MODE" == local || "$MODE" == candidate ]] || die "usage: Tools/release.sh beta | rc | local | candidate | notarize CANDIDATE_DIR"
[[ $# == 1 ]] || die "unexpected arguments"
VERSION="${GLINT_VERSION:-0.1.0}"
BUILD="${GLINT_BUILD:-14}"
[[ "$VERSION" =~ ^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})$ && "$BUILD" =~ ^[1-9][0-9]*$ ]] || die "invalid version/build"
TAG="v$VERSION"
if [[ "$MODE" == beta || "$MODE" == rc ]]; then
  if [[ "$MODE" == rc ]]; then
    NUMBER="${GLINT_RC:-5}"
  else
    NUMBER="${GLINT_BETA:?Set a new beta number}"
  fi
  [[ "$NUMBER" =~ ^[1-9][0-9]{0,8}$ ]] || die "invalid $MODE number"
  TAG="v$VERSION-$MODE.$NUMBER"
  GLINT_SIGNING_IDENTITY=-
  TEAM=""
else
  : "${GLINT_SIGNING_IDENTITY:?Set GLINT_SIGNING_IDENTITY to an installed signing identity SHA-1}"
  [[ "$GLINT_SIGNING_IDENTITY" =~ ^[A-Fa-f0-9]{40}$ ]] || die "use a signing identity SHA-1, not a shell expression or certificate name"
  IDENTITIES="$(security find-identity -v -p codesigning)"
  MATCH="$(printf '%s\n' "$IDENTITIES" | grep -i -F "$GLINT_SIGNING_IDENTITY" || true)"
  [[ -n "$MATCH" ]] || die "identity not available in this keychain"
  if [[ "$MODE" == candidate ]]; then
    [[ "$MATCH" == *'"Developer ID Application:'* ]] || die "candidate requires a Developer ID Application identity"
  fi
fi
command -v xcodegen >/dev/null || die "install XcodeGen first"
command -v python3 >/dev/null || die "Python 3 is required"
OUT="$GLINT_DIR/dist/Glint-$VERSION-$BUILD-arm64-$MODE-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$GLINT_DIR/dist"
mkdir "$OUT" # Exclusive: no previous artifact is removed or overwritten.
python3 "$GLINT_DIR/Tools/release_metadata.py" snapshot "$GLINT_DIR" "$OUT/source-before.json"
WORK="$(mktemp -d /private/tmp/GlintBuild.XXXXXXXX)"
trap 'rm -rf -- "$WORK"' EXIT
if [[ "$MODE" == beta || "$MODE" == rc ]]; then
  mkdir -p "$WORK/home/Library/Caches" "$WORK/module-cache"
  export HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" CLANG_MODULE_CACHE_PATH="$WORK/module-cache"
fi
python3 "$GLINT_DIR/Tools/release_metadata.py" stage "$GLINT_DIR" "$WORK/src" "$MODE"
xcodegen generate --spec "$WORK/src/project.yml" --project "$WORK/src" > "$OUT/generate.log" 2>&1
SIGN_FLAGS=()
if [[ "$MODE" == candidate ]]; then SIGN_FLAGS+=(OTHER_CODE_SIGN_FLAGS=--timestamp); fi
xcodebuild -project "$WORK/src/Glint.xcodeproj" -scheme Glint -configuration Release \
  -destination 'generic/platform=macOS' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath "$WORK/build" -resultBundlePath "$OUT/build.xcresult" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$GLINT_SIGNING_IDENTITY" DEVELOPMENT_TEAM="$TEAM" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" \
  ${SIGN_FLAGS[@]+"${SIGN_FLAGS[@]}"} build > "$OUT/build.log" 2>&1
xcrun xcresulttool get build-results --path "$OUT/build.xcresult" > "$OUT/build-result.json"
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r["status"]=="succeeded"; assert all(r[k]==0 for k in ("errorCount","warningCount","analyzerWarningCount")), r' "$OUT/build-result.json"
python3 "$GLINT_DIR/Tools/release_metadata.py" snapshot "$GLINT_DIR" "$OUT/source-after.json"
cmp "$OUT/source-before.json" "$OUT/source-after.json" || die "source changed during build; rebuild the candidate"
ditto "$WORK/build/Build/Products/Release/Glint.app" "$OUT/Glint.app"
for file in LICENSE NOTICE.md; do
  install -m 0644 "$NOTICES/$file" "$OUT/Glint.app/Contents/Resources/$file"
done
# Xcode can retain the embedded helper when only its signing settings changed. Assemble from the current tool
# product, then sign inside out with explicit Release entitlements before sealing the outer app.
executables=(Glint)
if [[ "$MODE" == local ]]; then
  ditto "$WORK/build/Build/Products/Release/GlintHelper" "$OUT/Glint.app/Contents/MacOS/GlintHelper"
  executables+=(GlintHelper)
fi
# Xcode's build (vs archive) action leaves local source and object paths in the debug map.
# Strip only the staged copies, before applying the final signatures. Keep the build's dSYMs.
for executable in "${executables[@]}"; do
  binary="$OUT/Glint.app/Contents/MacOS/$executable"
  codesign --remove-signature "$binary"
  xcrun strip -S "$binary"
done
plutil -insert GlintReleaseTag -string "$TAG" "$OUT/Glint.app/Contents/Info.plist"
TIMESTAMP=--timestamp=none
if [[ "$MODE" == candidate ]]; then TIMESTAMP=--timestamp; fi
if [[ "$MODE" == local ]]; then
  codesign --force --sign "$GLINT_SIGNING_IDENTITY" --identifier com.jaewoolee.Glint.helper --options runtime \
  "$TIMESTAMP" --entitlements "$GLINT_DIR/Helper/GlintHelper.Release.entitlements" "$OUT/Glint.app/Contents/MacOS/GlintHelper"
fi
APP_FLAGS=()
APP_FLAGS+=(--entitlements "$GLINT_DIR/App/Glint.entitlements")
codesign --force --sign "$GLINT_SIGNING_IDENTITY" --options runtime "$TIMESTAMP" \
  ${APP_FLAGS[@]+"${APP_FLAGS[@]}"} "$OUT/Glint.app"
verify_signature "$OUT/Glint.app"
codesign -dvv "$OUT/Glint.app" > "$OUT/signature.txt" 2>&1
lipo -archs "$OUT/Glint.app/Contents/MacOS/Glint" > "$OUT/architectures.txt"
[[ "$(cat "$OUT/architectures.txt")" == arm64 ]] || die "wrong architecture"
[[ "$(plutil -extract CFBundleVersion raw "$OUT/Glint.app/Contents/Info.plist")" == "$BUILD" ]] || die "build mismatch"
[[ "$(plutil -extract CFBundleShortVersionString raw "$OUT/Glint.app/Contents/Info.plist")" == "$VERSION" ]] || die "version mismatch"
if [[ "$MODE" == beta || "$MODE" == rc ]]; then
  ZIP="Glint-${TAG#v}-arm64.zip"
elif [[ "$MODE" == local ]]; then
  ZIP=Glint-LOCAL-TEST-ONLY.zip
  echo 'LOCAL TEST ONLY: development signed; not notarized or approved for public distribution.' > "$OUT/READ-ME-FIRST.txt"
else
  ZIP=candidate.zip
  echo 'CANDIDATE ONLY: Developer ID signed; run release.sh notarize before distribution.' > "$OUT/READ-ME-FIRST.txt"
fi
ditto -c -k --sequesterRsrc --keepParent "$OUT/Glint.app" "$OUT/$ZIP"
verify_archive "$ZIP"
python3 "$GLINT_DIR/Tools/release_metadata.py" manifest "$OUT" "$MODE" "$ZIP"
echo "Prepared $MODE package: $OUT/$ZIP"
