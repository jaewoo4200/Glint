#!/usr/bin/env python3
"""Offline acceptance by default. Optional public checks are read-only and never create a tag."""
import argparse
import json
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

sys.dont_write_bytecode = True
import release_metadata as metadata

PROJECT = pathlib.Path(__file__).resolve().parents[1]
REPO = "jaewoo4200/Glint"


def require(ok, label):
    if not ok:
        raise SystemExit("Release check failed: " + label)


def command(*args):
    return subprocess.check_output(args, cwd=PROJECT, text=True).strip()


def validate(out):
    manifest = json.loads((out / "manifest.json").read_text())
    tag = manifest["release_tag"]
    require(re.fullmatch(r"v\d+\.\d+\.\d+(?:-rc\.[1-9]\d*)?", tag), "version channel")
    rc = "-rc." in tag
    require(manifest["status"] == ("ad-hoc-release-candidate" if rc else "notarized"), "signing channel")
    require(rc or manifest.get("public_distribution_ready") is True, "stable distribution")
    require(not manifest["working_tree_dirty"] and not command("git", "status", "--porcelain"), "clean source required")
    require(manifest["git_head"] == command("git", "rev-parse", "HEAD"), "different commit")
    require(manifest["includes_helper"] is False and manifest["architectures"] == ["arm64"], "target")
    source = metadata.source_snapshot(PROJECT)
    require(source == json.loads((out / "source-before.json").read_text()) and
            metadata.digest(out / "source-before.json") == manifest["source_sha256"], "build inputs changed")
    archive = "Glint-" + tag[1:] + "-arm64.zip"
    require(archive == manifest["archive"], "asset name")
    checksum = metadata.digest(out / archive)
    require(checksum == manifest["archive_sha256"] and
            (out / "SHA256SUMS.txt").read_text().strip() == checksum + "  " + archive, "ZIP checksum")
    with tempfile.TemporaryDirectory() as tmp:
        command("ditto", "-x", "-k", out / archive, tmp)
        app = pathlib.Path(tmp) / "Glint.app"
        command("codesign", "--verify", "--deep", "--strict", app)
        metadata.check_paths(app, "rc" if rc else "candidate")
        info = subprocess.run(["codesign", "-dvv", app], stderr=subprocess.PIPE, text=True, check=True).stderr
        require("runtime" in info and ("Signature=adhoc" in info if rc else "TeamIdentifier=VJVTG9T37N" in info), "signing identity")
        require(not (app / "Contents/MacOS/GlintHelper").exists(), "helper bundled")
        require(metadata.app_digest(app) == manifest["app_sha256"], "installed payload")
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        for key, expected in [("GlintReleaseTag", tag), ("CFBundleVersion", manifest["build"]),
                              ("CFBundleShortVersionString", tag.split("-")[0][1:]),
                              ("CFBundleIdentifier", "com.jaewoolee.Glint")]:
            require(info[key] == expected, key)
        require(command("lipo", "-archs", app / "Contents/MacOS/Glint") == "arm64", "architecture")
        for name in ("LICENSE", "NOTICE.md"):
            require(metadata.digest(app / "Contents/Resources" / name) == source[name], name)
        if not rc:
            command("xcrun", "stapler", "validate", app)
            command("spctl", "--assess", "--type", "execute", app)
    return manifest


def public(out, manifest, published):
    sha = manifest["git_head"]
    tag = manifest["release_tag"]
    def api(path):
        return json.loads(command("gh", "api", f"repos/{REPO}/{path}"))
    if not published:
        require(api("commits/main")["sha"] == sha, "build from matching public main")
    runs = api("actions/workflows/rc-validation.yml/runs?branch=main&event=push&head_sha=" + sha)["workflow_runs"]
    require(runs and runs[0]["head_sha"] == sha and runs[0]["conclusion"] == "success", "required macOS CI")
    files = (manifest["archive"], "SHA256SUMS.txt")
    if not published:
        tags = command("git", "ls-remote", "--tags", f"https://github.com/{REPO}.git", "refs/tags/" + tag)
        require(not tags, "tag already exists")
        return
    require(api("commits/" + tag)["sha"] == sha, "tag moved")
    release = api("releases/tags/" + tag)
    require(release["tag_name"] == tag and not release["draft"] and release["prerelease"] == ("-rc." in tag), "release channel")
    assets = {v["name"]: v for v in release["assets"]}
    require(set(assets) == set(files), "unexpected or missing assets")
    with tempfile.TemporaryDirectory() as tmp:
        def download(url, name):
            dest = pathlib.Path(tmp) / name
            command("curl", "-q", "-fsSL", "--proto", "=https", "--max-time", "120", "--retry", "2", url, "-o", dest)
            return dest
        for name in files:
            data = download(f"https://github.com/{REPO}/releases/download/{tag}/{name}", name)
            require(assets[name]["state"] == "uploaded" and metadata.digest(data) == metadata.digest(out / name), name)
        data = download(f"https://codeload.github.com/{REPO}/zip/refs/tags/{tag}", "source.zip")
        with zipfile.ZipFile(data) as archive:
            require(archive.comment.decode() == sha, "anonymous source commit")
            sources = {i.filename.split("/", 1)[1]: i for i in archive.infolist() if not i.is_dir()}
            root = PROJECT.parent
            require(set(sources) == set(command("git", "-c", "core.quotepath=false", "ls-files", "--full-name", ":/").splitlines()), "source paths")
            for name, item in sources.items():
                require(archive.read(item) == (root / name).read_bytes(), "published source " + name)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("directory", type=pathlib.Path)
    p.add_argument("--public", choices=("before-tag", "published"))
    args = p.parse_args()
    directory = args.directory.resolve()
    m = validate(directory)
    if args.public:
        public(directory, m, args.public == "published")
    print("PASS", args.public or "local", m["release_tag"], m["git_head"], m["archive_sha256"])
