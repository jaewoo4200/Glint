#!/usr/bin/env python3
"""Publish only the verified RC, explicitly. Without --publish run only the local check."""
import argparse
import pathlib
import sys

sys.dont_write_bytecode = True
from check_release import PROJECT, REPO, command, public, require, validate


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("directory", type=pathlib.Path)
    parser.add_argument("--publish", action="store_true")
    args = parser.parse_args()
    out = args.directory.resolve()
    manifest = validate(out)
    tag = manifest["release_tag"]
    version, channel, number = tag[1:].partition("-rc.")
    require(channel and number, "RC only")
    notes = PROJECT / "docs" / ("rc" + number + ".md")
    title = f"Glint {version} RC {number}"
    require(notes.read_text().startswith("# " + title + " · 빌드 " + str(manifest["build"]) + "\n"), "release notes")
    if not args.publish:
        print("PASS local only. No changes on GitHub.", tag)
        return
    public(out, manifest, False)
    print(command("gh", "release", "create", tag, "--repo", REPO, "--prerelease",
                  "--target", manifest["git_head"], "--title", title, "--notes-file", notes,
                  out / manifest["archive"], out / "SHA256SUMS.txt"))
    public(out, manifest, True)
    print("PASS public", tag)


if __name__ == "__main__":
    main()
