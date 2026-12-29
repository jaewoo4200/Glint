#!/bin/bash
# Glint developer commands.
#
#   Tools/dev.sh gen                 XcodeGen: project.yml -> Glint.xcodeproj
#   Tools/dev.sh build               xcodebuild the Glint app (Debug) into Glint/.build-xcode; fails on any warning
#   Tools/dev.sh test                swift test (package), then xcodebuild test; fails on any warning
#   Tools/dev.sh run                 build, then open the built app
#   Tools/dev.sh signing [TEAMID]    write Signing.local.xcconfig from the keychain's Apple Development identity
#
# Every path is absolute and the toolchain is pinned to Xcode (xcode-select may point at the Command Line Tools).
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

GLINT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PACKAGE_DIR="$GLINT_DIR/GlintKit"
PROJECT="$GLINT_DIR/Glint.xcodeproj"
DERIVED_DIR="$GLINT_DIR/.build-xcode"
RESULTS_DIR="$DERIVED_DIR/results"
SIGNING_LOCAL="$GLINT_DIR/Signing.local.xcconfig"
XCODEGEN="${XCODEGEN:-$(command -v xcodegen || echo /opt/homebrew/bin/xcodegen)}"
APP="$DERIVED_DIR/Build/Products/Debug/Glint.app"
KEEP_RESULTS=6

stamp() { date +%Y%m%d-%H%M%S; }

require_project() {
  if [[ ! -d "$PROJECT" ]]; then
    echo "dev.sh: $PROJECT is missing, run: Tools/dev.sh gen" >&2
    exit 66
  fi
}

prune_results() {
  local action="$1" old
  [[ -d "$RESULTS_DIR" ]] || return 0
  while IFS= read -r old; do
    rm -rf "$old"
  done < <(ls -1td "$RESULTS_DIR/$action-"*.xcresult 2>/dev/null | tail -n +$((KEEP_RESULTS + 1)))
}

# Zero warnings is a rule: the Swift settings already turn warnings into errors; this catches the rest
# (linker, asset catalogs, script phases).
require_no_warnings() {
  local bundle="$1" counts
  counts="$(xcrun xcresulttool get build-results --path "$bundle" \
    | sed -n -E 's/^ *"(warningCount|analyzerWarningCount)" : ([0-9]+).*/\2/p')"
  if [[ -z "$counts" ]]; then
    echo "dev.sh: could not read warning counts from $bundle" >&2
    exit 1
  fi
  for count in $counts; do
    if (( count > 0 )); then
      echo "dev.sh: the build has warnings (see $bundle); the project allows none" >&2
      exit 1
    fi
  done
}

xcb() {
  local action="$1"
  shift
  local extra=()
  if [[ -f "$SIGNING_LOCAL" ]]; then extra+=(-allowProvisioningUpdates); fi
  mkdir -p "$RESULTS_DIR"
  prune_results "$action"
  local bundle
  bundle="$RESULTS_DIR/$action-$(stamp).xcresult"
  xcodebuild -project "$PROJECT" -scheme Glint -configuration Debug \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED_DIR" \
    -resultBundlePath "$bundle" \
    ${extra[@]+"${extra[@]}"} "$@" "$action"
  require_no_warnings "$bundle"
}

cmd_gen() {
  "$XCODEGEN" generate --spec "$GLINT_DIR/project.yml" --project "$GLINT_DIR"
}

cmd_build() {
  require_project
  xcb build
  echo "dev.sh: built $APP"
}

cmd_test() {
  require_project
  swift test --package-path "$PACKAGE_DIR" --skip Snapshot
  xcb test
}

cmd_run() {
  cmd_build
  open "$APP"
}

write_signing_local() {
  local team="$1" source="$2"
  cat > "$SIGNING_LOCAL" <<EOT
// Written by Tools/dev.sh signing on $(date +%Y-%m-%d) from $source.
// Gitignored. Delete it to go back to ad-hoc signing.
DEVELOPMENT_TEAM = $team
CODE_SIGN_STYLE = Automatic
CODE_SIGN_IDENTITY = Apple Development
EOT
  echo "dev.sh: wrote $SIGNING_LOCAL (team $team). Next: Tools/dev.sh gen && Tools/dev.sh build"
}

cmd_signing() {
  if [[ $# -gt 0 ]]; then
    if [[ ! "$1" =~ ^[A-Z0-9]{10}$ ]]; then
      echo "dev.sh: a Team ID is 10 capital letters or digits" >&2
      exit 64
    fi
    write_signing_local "$1" "the Team ID given on the command line"
    return
  fi
  local identities sha pem subject team
  identities="$(security find-identity -v -p codesigning)"
  sha="$(printf '%s\n' "$identities" | sed -n -E 's/^ *[0-9]+\) ([0-9A-F]{40}) "Apple Development.*/\1/p' | head -n 1)"
  if [[ -z "$sha" ]]; then
    echo "dev.sh: no valid \"Apple Development\" signing identity in the keychain; builds stay ad-hoc." >&2
    exit 1
  fi
  pem="$(security find-certificate -a -Z -p -c "Apple Development" \
    | awk -v sha="$sha" '/^SHA-1 hash:/ { keep = ($3 == sha) } keep && /BEGIN CERTIFICATE/,/END CERTIFICATE/ { print }')"
  subject="$(printf '%s\n' "$pem" | openssl x509 -noout -subject -nameopt multiline)"
  team="$(printf '%s\n' "$subject" | sed -n 's/^ *organizationalUnitName *= *//p' | head -n 1)"
  if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
    echo "dev.sh: could not read a Team ID (OU) from the certificate subject" >&2
    exit 1
  fi
  write_signing_local "$team" "the keychain identity $sha"
}

case "${1:-}" in
  gen) cmd_gen ;;
  build) cmd_build ;;
  test) cmd_test ;;
  run) cmd_run ;;
  signing) shift; cmd_signing "$@" ;;
  *)
    echo "usage: Tools/dev.sh gen | build | test | run | signing [TEAMID]" >&2
    exit 64
    ;;
esac
