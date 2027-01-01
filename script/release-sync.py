#!/usr/bin/env python3
"""release-sync.py - Ensure the GitHub release matches the flake.nix version.

flake.nix is the single source of truth for the project version. This script
is called from CI on every push to main and makes sure the GitHub release
(and its tag) are in sync with it:

- flake.nix version has a release already  -> ensure assets are uploaded
- flake.nix version has no release, and no
  newer release exists                      -> create release v<version>
- a release newer than flake.nix exists      -> fail: version was not bumped

Usage:
  release-sync.py <version> <asset>... [--sha <commit-sha>]

Environment:
  GH_TOKEN  - token used for gh CLI calls (set by CI)
"""

import argparse
import json
import os
import re
import subprocess
import sys


def sh(*args, check=True):
    """Run a command, returning stdout; on failure exit with gh's message."""
    proc = subprocess.run(
        args, capture_output=True, text=True, env=os.environ.copy()
    )
    if check and proc.returncode != 0:
        sys.stderr.write(proc.stderr or proc.stdout)
        sys.exit(proc.returncode)
    return proc.stdout


def existing_releases():
    out = sh("gh", "release", "list", "--json", "tagName")
    return sorted(
        (r["tagName"] for r in json.loads(out)),
        key=lambda t: version_key(t.lstrip("v")),
    )


def version_key(version):
    """Sort key for a version string (numeric parts only)."""
    return tuple(int(p) for p in re.findall(r"\d+", version))


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("version", help="version from flake.nix, e.g. 0.3.0")
    parser.add_argument(
        "assets", nargs="+",
        help="artifact paths to attach to the release",
    )
    parser.add_argument(
        "--sha",
        default=os.environ.get("GITHUB_SHA", "HEAD"),
        help="commit the release tag should point at",
    )
    args = parser.parse_args()

    version = args.version.lstrip("v")
    tag = f"v{version}"
    assets = args.assets
    checksums = [f"{a}.sha256" for a in assets]
    releases = existing_releases()

    if tag in releases:
        print(f"Release {tag} already exists; ensuring assets are present")
        existing = {
            r["name"] for r in json.loads(
                sh("gh", "release", "view", tag, "--json", "assets")
            )["assets"]
        }
        missing = [
            a for a in assets + checksums
            if os.path.basename(a) not in existing
        ]
        if missing:
            print(f"Uploading missing assets: {', '.join(missing)}")
            sh("gh", "release", "upload", tag, *missing, "--clobber")
        else:
            print("Assets already uploaded; everything in sync")
        return 0

    newer = [t for t in releases if version_key(t.lstrip("v")) > version_key(version)]
    if newer:
        print(
            f"::error::flake.nix version {version} is behind existing "
            f"release(s): {', '.join(newer)}. Bump the version in flake.nix, "
            f"Cargo.toml, Cargo.lock and script/build.sh.",
            file=sys.stderr,
        )
        return 1

    print(f"Creating release {tag} at {args.sha}")
    sh(
        "gh", "release", "create", tag,
        *assets, *checksums,
        "--target", args.sha,
        "--title", f"PortkeyMacTray {tag}",
        "--generate-notes",
    )
    print(f"Created release {tag}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
