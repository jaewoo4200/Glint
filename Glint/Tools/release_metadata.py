#!/usr/bin/env python3
"""Release provenance. Never reads Signing.local.xcconfig, keychain data, or user files."""
import hashlib
import json
import pathlib
import plistlib
import subprocess
import sys
import shutil
import re
import os
import pwd


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + '\n')


def source_snapshot(root):
    files = []
    for folder in ('App', 'Helper', 'GlintKit/Core', 'GlintKit/HelperKit',
                   'GlintKit/AutomationCore', 'GlintKit/Automation', 'GlintKit/Fakes', 'GlintKit/Features'):
        files.extend(p for p in (root / folder).rglob('*') if p.is_file() and p.name != '.DS_Store')
    files += [root / p for p in ('project.yml', 'Signing.xcconfig', 'GlintKit/Package.swift')]
    snapshot = {str(p.relative_to(root)): digest(p) for p in sorted(files)}
    notices = root if (root / "LICENSE").is_file() else root.parent
    for name in ("LICENSE", "NOTICE.md"):
        snapshot[name] = digest(notices / name)
    return snapshot


def app_digest(app):
    # Mach-O + resources + embedded helper + signature. Stapling adds a ticket, so recompute after notarization.
    files = {str(p.relative_to(app)): digest(p) for p in sorted(app.rglob('*')) if p.is_file() and not p.is_symlink()}
    return hashlib.sha256(json.dumps(files, sort_keys=True).encode()).hexdigest()


def stage(root, dest, mode):
    # Only project inputs, never the working tree, local signing overrides or previous products.
    dest.mkdir()
    for path in ("App", "GlintKit/Core", "GlintKit/Features", "GlintKit/HelperKit",
                 "GlintKit/AutomationCore", "GlintKit/Automation", "GlintKit/Fakes", "GlintKit/Dev", "GlintKit/Tests"):
        shutil.copytree(root / path, dest / path, ignore=shutil.ignore_patterns(".DS_Store"))
    shutil.copyfile(root / "Signing.xcconfig", dest / "Signing.xcconfig")
    manifest = (root / "GlintKit/Package.swift").read_text()
    dependency = 'name: "GlintFeatures", dependencies: ["GlintCore", "GlintFakes", "GlintAutomation"]'
    if manifest.count(dependency) != 1:
        raise SystemExit("Review distribution dependencies after Package.swift changes")
    (dest / "GlintKit/Package.swift").write_text(manifest.replace(dependency, 'name: "GlintFeatures", dependencies: ["GlintCore", "GlintAutomation"]'))
    spec = json.loads(subprocess.check_output([
        '/usr/bin/ruby', '-ryaml', '-rjson', '-e', 'puts JSON.generate(YAML.safe_load(File.read(ARGV.fetch(0))))',
        str(root / 'project.yml')]))
    spec.pop("fileGroups", None)
    target = spec["targets"]["Glint"]
    scheme = spec["schemes"]["Glint"]
    scheme.pop("test", None)
    scheme.pop("run", None)
    if mode != "local":
        # User-approved document automation needs Apple Events even without the privileged helper.
        del spec["targets"]["GlintHelper"]
        del scheme["build"]["targets"]["GlintHelper"]
        target["dependencies"] = [d for d in target["dependencies"] if d.get("target") != "GlintHelper"]
        target["sources"] = [s for s in target["sources"] if not s["path"].startswith("Helper/")]
    else:
        shutil.copytree(root / "Helper", dest / "Helper", ignore=shutil.ignore_patterns(".DS_Store"))
    write(dest / "project.yml", spec)  # JSON is a YAML subset.


def check_paths(app, mode):
    # Do not include a builder's user directory or checkout in a downloadable binary.
    roots = (pathlib.Path.home(), pathlib.Path(__file__).resolve().parents[2])
    markers = [str(root).encode() + b'/' for root in roots if root != root.parent]
    markers += [b'/.build-release/', os.fsencode(pwd.getpwuid(os.getuid()).pw_dir + '/')]
    markers += [b'/private/tmp/', b'/GlintBuild.', b'GlintFakeData', b'GlintCaptureAppearance',
                b'GlintClutterCapture', b'GlintSpaceMapCapture', b'GlintPerformanceCapture',
                b'GlintAppsCapture', b'GlintFakes', b'/Users/jaewoo/', b'demo@example.com',
                b'-----BEGIN PRIVATE KEY', b'github_pat_']
    names = ['Glint'] if mode != 'local' else ['Glint', 'GlintHelper']
    if mode != 'local':
        allowed = {'Info.plist', 'PkgInfo', 'MacOS/Glint', 'Resources/Assets.car',
                   'Resources/AppIcon.icns', '_CodeSignature/CodeResources', 'Resources/LICENSE', 'Resources/NOTICE.md',
                   'Resources/en.lproj/InfoPlist.strings', 'Resources/ko.lproj/InfoPlist.strings'}
        contents = app / 'Contents'
        files = {f.relative_to(contents).as_posix() for f in contents.rglob('*') if f.is_file()}
        if files != allowed or any(f.is_symlink() for f in app.rglob('*')):
            raise SystemExit('Unexpected files in helper-free package: ' + str(files ^ allowed))
    for name in names:
        data = (app / 'Contents/MacOS' / name).read_bytes()
        if any(marker in data for marker in markers) or re.search(rb'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.(?:com|net|org|kr)\b', data):
            raise SystemExit(f'{name} contains a development marker, email address or local path')


def stable_name(manifest):
    version = manifest["version"]
    assert re.fullmatch(r"(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}", version)
    assert manifest["release_tag"] == "v" + version and manifest["includes_helper"] is False
    return f"Glint-{version}-arm64.zip"


if __name__ == '__main__':
    action = sys.argv[1]
    out = pathlib.Path(sys.argv[2]).resolve()
    if action == 'stable-name':
        print(stable_name(json.loads((out / "manifest.json").read_text())))
    elif action == 'check-paths':
        check_paths(out, sys.argv[3] if len(sys.argv) > 3 else 'candidate')
    elif action == 'stage':
        stage(out, pathlib.Path(sys.argv[3]), sys.argv[4])
    elif action == 'snapshot':
        write(pathlib.Path(sys.argv[3]), source_snapshot(out))
    elif action == 'manifest':
        mode, archive = sys.argv[3:5]
        with (out / 'Glint.app/Contents/Info.plist').open('rb') as stream:
            info = plistlib.load(stream)
        source = json.loads((out / 'source-before.json').read_text())
        repo = pathlib.Path(__file__).resolve().parents[2]
        manifest = {
            'status': {'local': 'local-test-only', 'beta': 'ad-hoc-prerelease', 'rc': 'ad-hoc-release-candidate', 'candidate': 'awaiting-notarization'}[mode],
            'includes_helper': mode == 'local', 'release_tag': info['GlintReleaseTag'],
            'public_distribution_ready': False,
            'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
            'minimum_macos': info['LSMinimumSystemVersion'], 'architectures': ['arm64'],
            'git_head': subprocess.check_output(['git', '-C', str(repo), 'rev-parse', 'HEAD'], text=True).strip(),
            'working_tree_dirty': bool(subprocess.check_output(['git', '-C', str(repo), 'status', '--porcelain'])),
            'source_files': len(source),
            'source_sha256': digest(out / 'source-before.json'),
            'app_sha256': app_digest(out / 'Glint.app'),
            'archive': archive, 'archive_sha256': digest(out / archive),
        }
        write(out / 'manifest.json', manifest)
    elif action in ('validate-candidate', 'notarized'):
        path = out / 'manifest.json'
        manifest = json.loads(path.read_text())
        if action == 'validate-candidate':
            stable_name(manifest)
            assert manifest['status'] == 'awaiting-notarization', 'not an unsubmitted candidate'
            assert app_digest(out / 'Glint.app') == manifest['app_sha256'], 'candidate app changed'
            assert digest(out / 'candidate.zip') == manifest['archive_sha256'], 'candidate ZIP changed'
        else:
            result = json.loads((out / 'notary-result.json').read_text())
            assert result['status'] == 'Accepted'
            manifest.update(status='notarized', public_distribution_ready=True,
                            notary_submission_id=result['id'], archive=stable_name(manifest),
                            app_sha256=app_digest(out / 'Glint.app'),
                            archive_sha256=digest(out / stable_name(manifest)))
            write(path, manifest)
            (out / 'READ-ME-FIRST.txt').write_text('Notarized Apple silicon build. macOS 26 or later. See manifest.json.\n')
    else:
        raise SystemExit('unknown command')
