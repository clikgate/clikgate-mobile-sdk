#!/usr/bin/env python3
"""Publishes an iOS release that is already built: the GitHub release and the Swift Package Manager mirror.

Every step can be run again. What is already published is left alone when it is exactly what this run would publish,
and stops the run when it isn't: a published version never changes. Nothing is built here, so a re-run of the job
publishes the very files of the first attempt (ios.yml builds them in a job of their own).

    publish_ios_release.py check-mirror VERSION DIR      the mirror can take DIR as VERSION (nothing is pushed)
    publish_ios_release.py draft TAG TITLE NOTES FILE…   the GitHub release with its files, as a draft nobody sees
    publish_ios_release.py mirror VERSION DIR            pushes DIR to the mirror's main and tags it, both or neither
    publish_ios_release.py public TAG FILE…              makes the draft public
    publish_ios_release.py self-test

In this order the release becomes public last, when the mirror has the version.
Environment: MIRROR_URL (with push access) for the mirror; GH_TOKEN and GH_REPO for `gh`.
"""
from __future__ import annotations

import filecmp
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


class Stop(Exception):
    pass


def run(*args: str, cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    done = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    if check and done.returncode:
        message = f"{args[0]} {args[1]} failed ({done.returncode}): {(done.stderr or done.stdout).strip()}"
        url = os.environ.get("MIRROR_URL")
        raise Stop(message.replace(url, "the mirror") if url else message)
    return done


# ---- The mirror


def prepare(version: str, source: Path, repo: Path) -> tuple[bool, str]:
    """A repository at `repo` with one commit of `source`, tagged `version`. Whether the mirror already has the same
    content under that tag, and the commit its main is at now. Stops when the tag holds something else."""
    url = os.environ["MIRROR_URL"]
    if not (source / "Package.swift").is_file():
        raise Stop(f"{source} has no Package.swift")
    shutil.copytree(source, repo)
    run("git", "init", "-q", "-b", "main", cwd=repo)
    run("git", "config", "user.name", "clikgate-release-bot", cwd=repo)
    run("git", "config", "user.email", "dev@clikgate.com", cwd=repo)
    run("git", "add", "-A", "--force", cwd=repo)
    run("git", "commit", "-q", "-m", f"Clikgate iOS SDK {version}", cwd=repo)
    tree = run("git", "rev-parse", "HEAD^{tree}", cwd=repo).stdout.strip()
    refs = dict(reversed(line.split("\t")) for line in run("git", "ls-remote", url, cwd=repo).stdout.splitlines())
    if f"refs/tags/{version}" in refs:
        run("git", "fetch", "-q", "--depth=1", url, f"refs/tags/{version}", cwd=repo)
        if run("git", "rev-parse", "FETCH_HEAD^{tree}", cwd=repo).stdout.strip() != tree:
            changed = run("git", "diff", "--stat", "FETCH_HEAD", "HEAD", cwd=repo).stdout.strip()
            raise Stop(f"the mirror already has a tag {version} with other content. A version never changes:\n{changed}")
        return True, refs.get("refs/heads/main", "")
    run("git", "tag", version, cwd=repo)
    return False, refs.get("refs/heads/main", "")


def mirror(version: str, source: Path, dry_run: bool) -> str:
    with tempfile.TemporaryDirectory() as tmp:
        repo = Path(tmp) / "mirror"
        there, main = prepare(version, source, repo)
        if there:
            return f"the mirror already has {version} with this content: nothing to push"
        # main and the tag in one transaction; main only from where it was just seen
        push = ["git", "push", "--atomic", f"--force-with-lease=refs/heads/main:{main}"]
        run(*push, *(["--dry-run"] if dry_run else []), os.environ["MIRROR_URL"], "main", version, cwd=repo)
        return f"the mirror can take {version}" if dry_run else f"pushed {version} to the mirror"


# ---- The GitHub release


def release_of(tag: str) -> dict | None:
    done = run("gh", "release", "view", tag, "--json", "isDraft,assets", check=False)
    if done.returncode == 0:
        return json.loads(done.stdout)
    if "release not found" in done.stderr:
        return None
    raise Stop(f"gh release view failed: {done.stderr.strip()}")


def missing_files(tag: str, release: dict, files: list[Path]) -> list[Path]:
    """The files the release lacks. Stops when it has another file, or one of these with other content."""
    there = {a["name"] for a in release["assets"]}
    ours = {f.name: f for f in files}
    extra = sorted(there - set(ours))
    if extra:
        raise Stop(f"the release {tag} already has other files: {', '.join(extra)}")
    with tempfile.TemporaryDirectory() as tmp:
        for name in sorted(there):
            run("gh", "release", "download", tag, "--pattern", name, "--dir", tmp)
            if not filecmp.cmp(Path(tmp) / name, ours[name], shallow=False):
                raise Stop(f"the release {tag} already has {name} with other content. A version never changes")
    return [f for f in files if f.name not in there]


def draft(tag: str, title: str, notes: str, files: list[Path]) -> str:
    for f in files:
        if not f.is_file():
            raise Stop(f"{f} is missing")
    release = release_of(tag)
    if release is None:
        run("gh", "release", "create", tag, "--draft", "--verify-tag", "--title", title, "--notes", notes, *map(str, files))
        return f"drafted the release {tag} with {len(files)} files"
    missing = missing_files(tag, release, files)
    if not release["isDraft"]:
        if missing:
            raise Stop(f"the release {tag} is public and lacks {', '.join(f.name for f in missing)}")
        return f"the release {tag} is already public with these files"
    if missing:
        run("gh", "release", "upload", tag, *map(str, missing))
    return f"the draft of {tag} has its {len(files)} files"


def public(tag: str, files: list[Path]) -> str:
    release = release_of(tag)
    if release is None:
        raise Stop(f"there is no draft of {tag}")
    missing = missing_files(tag, release, files)
    if missing:
        raise Stop(f"the release {tag} lacks {', '.join(f.name for f in missing)}")
    if not release["isDraft"]:
        return f"the release {tag} is already public with these files"
    run("gh", "release", "edit", tag, "--draft=false")
    return f"the release {tag} is public"


# ---- Self-test: a bare repository for the mirror, and a `gh` that keeps releases in a folder

FAKE_GH = '''#!/usr/bin/env python3
import json, os, pathlib, shutil, sys
root = pathlib.Path(os.environ["FAKE_GH"]); _, what, tag, *rest = sys.argv[1:]
home = root / tag
if what == "create":
    files = rest[rest.index("--notes") + 2:]; home.mkdir(); (root / (tag + ".draft")).touch()
    for f in files: shutil.copy(f, home)
elif not home.is_dir(): sys.exit("release not found")
elif what == "view": print(json.dumps({"isDraft": (root / (tag + ".draft")).exists(), "assets": [{"name": p.name} for p in home.iterdir()]}))
elif what == "download": shutil.copy(home / rest[1], rest[3])
elif what == "upload": [shutil.copy(f, home) for f in rest]
elif what == "edit": (root / (tag + ".draft")).unlink()
else: sys.exit("unknown: " + what)
'''


def self_test() -> int:
    failures: list[str] = []

    def expect(name: str, wanted: str, action, *args) -> None:
        try:
            got = "ok: " + action(*args)
        except Stop as e:
            got = f"stop: {e}"
        if not got.startswith(wanted.split("…")[0]) or (("…" in wanted) and wanted.split("…")[1] not in got):
            failures.append(f"{name}: expected {wanted!r}, got {got!r}")

    with tempfile.TemporaryDirectory() as tmp_name:
        tmp = Path(tmp_name)
        bare = tmp / "mirror.git"
        run("git", "init", "-q", "--bare", "-b", "main", str(bare))
        os.environ["MIRROR_URL"] = str(bare)
        refs = lambda: run("git", "ls-remote", str(bare)).stdout  # noqa: E731

        def package(name: str, text: str) -> Path:
            d = tmp / name
            (d / "Sources").mkdir(parents=True)
            (d / "Package.swift").write_text("// package")
            (d / "Sources" / "A.swift").write_text(text)
            return d

        one, two, other = package("one", "1"), package("two", "2"), package("other", "x")
        expect("mirror check", "ok: the mirror can take 1.0.0", mirror, "1.0.0", one, True)
        if refs():
            failures.append("mirror check: something was pushed")
        expect("first push", "ok: pushed 1.0.0", mirror, "1.0.0", one, False)
        first = refs()
        expect("push again", "ok: the mirror already has 1.0.0", mirror, "1.0.0", one, False)
        expect("same tag, other content", "stop: the mirror already has a tag 1.0.0 with other content…A.swift", mirror, "1.0.0", other, False)
        expect("check, same tag, other content", "stop: the mirror already has a tag 1.0.0 with other content", mirror, "1.0.0", other, True)
        if refs() != first:
            failures.append("a re-run changed the mirror")
        expect("next version", "ok: pushed 2.0.0", mirror, "2.0.0", two, False)
        second = refs()
        expect("an older version's job again", "ok: the mirror already has 1.0.0", mirror, "1.0.0", one, False)
        if refs() != second or second.count("refs/tags/") != 2:
            failures.append("an older version's re-run moved the mirror")
        # Both or neither: a mirror that refuses the tag keeps its main
        hook = bare / "hooks" / "update"
        hook.parent.mkdir(exist_ok=True)
        hook.write_text('#!/bin/sh\ncase "$1" in refs/tags/*) exit 1 ;; esac\n')
        hook.chmod(0o755)
        expect("a refused tag", "stop: git push failed", mirror, "3.0.0", other, False)
        if refs() != second:
            failures.append("a refused tag left main changed")
        hook.unlink()
        expect("after the refusal", "ok: pushed 3.0.0", mirror, "3.0.0", other, False)
        os.environ["MIRROR_URL"] = str(tmp / "nowhere.git")
        expect("no access", "stop: git ls-remote failed", mirror, "4.0.0", two, True)
        expect("the URL isn't printed", "stop: …the mirror", mirror, "4.0.0", two, True)

        bin_dir = tmp / "bin"
        bin_dir.mkdir()
        (bin_dir / "gh").write_text(FAKE_GH)
        (bin_dir / "gh").chmod(0o755)
        os.environ["PATH"] = f"{bin_dir}:{os.environ['PATH']}"
        os.environ["FAKE_GH"] = str(tmp / "releases")
        (tmp / "releases").mkdir()
        a, b, changed = tmp / "a.zip", tmp / "b.zip", tmp / "changed" / "a.zip"
        a.write_text("a")
        b.write_text("b")
        changed.parent.mkdir()
        changed.write_text("c")
        expect("public without a draft", "stop: there is no draft", public, "v1", [a, b])
        expect("a file is missing", "stop: ", draft, "v1", "t", "n", [a, tmp / "none.zip"])
        expect("draft", "ok: drafted", draft, "v1", "t", "n", [a, b])
        expect("draft again", "ok: the draft of v1 has its 2 files", draft, "v1", "t", "n", [a, b])
        (tmp / "releases" / "v1" / "b.zip").unlink()
        expect("public, incomplete", "stop: the release v1 lacks b.zip", public, "v1", [a, b])
        expect("an upload that broke off", "ok: the draft of v1 has its 2 files", draft, "v1", "t", "n", [a, b])
        expect("draft, other content", "stop: the release v1 already has a.zip with other content", draft, "v1", "t", "n", [changed, b])
        expect("public", "ok: the release v1 is public", public, "v1", [a, b])
        expect("public again", "ok: the release v1 is already public", public, "v1", [a, b])
        expect("draft after public", "ok: the release v1 is already public", draft, "v1", "t", "n", [a, b])
        expect("public, other content", "stop: the release v1 already has a.zip with other content", draft, "v1", "t", "n", [changed, b])
        expect("public, another file", "stop: the release v1 already has other files: b.zip", draft, "v1", "t", "n", [a])
        (tmp / "releases" / "v1" / "b.zip").unlink()
        expect("public, a file short", "stop: the release v1 is public and lacks b.zip", draft, "v1", "t", "n", [a, b])
    if failures:
        print("publish_ios_release self-test failed:")
        for f in failures:
            print(f"  {f}")
        return 1
    print("publish_ios_release self-test: ok")
    return 0


def main(argv: list[str]) -> int:
    try:
        match argv:
            case ["self-test"]:
                return self_test()
            case ["check-mirror", version, source]:
                print(mirror(version, Path(source), dry_run=True))
            case ["mirror", version, source]:
                print(mirror(version, Path(source), dry_run=False))
            case ["draft", tag, title, notes, _, *_]:
                print(draft(tag, title, notes, [Path(f) for f in argv[4:]]))
            case ["public", tag, _, *_]:
                print(public(tag, [Path(f) for f in argv[2:]]))
            case _:
                print(__doc__, file=sys.stderr)
                return 2
    except Stop as e:
        print(f"error: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
