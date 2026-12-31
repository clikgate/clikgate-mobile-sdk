#!/usr/bin/env python3
"""Copies the native iOS SDK's sources into the Flutter and React Native packages.

With CocoaPods, the Flutter plugin and the React Native packages compile the native iOS SDK from these copies, inside
their own pod: an app gets exactly the iOS SDK its package was released with, and nothing is fetched from a pod repo.
(Swift Package Manager apps of the Flutter plugin use the Clikgate Swift package instead; the copy isn't built there.)

ios/Sources stays the one source of truth. Each package's `ios/BundledSDK` folder is generated from it by this script
and never edited by hand. The copy is byte for byte the same, except for the few rewrites listed in TARGETS, which
every package needs because the SDK's modules are compiled into the package's own module:

  - `import` lines of SDK modules that are now the package's own module, or another package's module, are changed;
  - the Objective-C name of the `Clikgate` class gets the package's prefix, so an app that also links the Clikgate
    Swift package has no two Objective-C classes of one name. The push module's `ClikgatePushExtras` gets it too, in
    both places it is written: where the class is declared, and where the core looks it up by name.

Every rewrite must match exactly as often as expected, so a change to the SDK's sources that a rewrite no longer fits
stops this script instead of shipping a copy that differs silently.

Usage:
  scripts/bundle_ios_sdk.py [package ...]            write the copies (all packages when none is named)
  scripts/bundle_ios_sdk.py --check [package ...]    fail when a copy differs from what this script writes
  npm pack --dry-run --json | scripts/bundle_ios_sdk.py --expect-in-npm-pack <package>
  scripts/bundle_ios_sdk.py --expect-in-pub flutter  fail when the files `dart pub publish` uploads lack a file of
                                                     the copy (npm: the same with `npm pack`'s file list)
  scripts/bundle_ios_sdk.py --self-test              the checks above find what they should, and only that
  scripts/bundle_ios_sdk.py --check-podfile-lock <Podfile.lock> <pod> [<pod> ...]
                                                     fail when a CocoaPods install took one of the native SDK's own
                                                     pods (from a pod repo or a path), or lacks one of the named pods
"""
from __future__ import annotations

import filecmp
import json
import re
import shutil
import sys
import tempfile
from dataclasses import dataclass, field, replace
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "ios" / "Sources"
BUNDLE_DIR = "BundledSDK"


@dataclass(frozen=True)
class Rewrite:
    """A regular expression replaced in every Swift file of the copy, with how often it must match in all of them."""

    pattern: str
    replacement: str
    count: int


@dataclass(frozen=True)
class Target:
    package: str  # the package folder at the root of this repository
    ios_dir: str  # its iOS folder; the copy goes to <ios_dir>/BundledSDK
    modules: tuple[str, ...]  # folders of ios/Sources
    podspec: str  # the native pod whose version this copy is, or (an add-on with no pod) the Swift file of its version
    rewrites: tuple[Rewrite, ...] = field(default_factory=tuple)
    name: str = ""  # for an add-on with no pod: its name in VERSION (its version is read from `podspec`, the Swift file)


def _objc_class_name(prefix: str) -> Rewrite:
    return Rewrite(r"^@objc\(Clikgate\)$", f"@objc({prefix})", 1)


def _push_extras_name(name: str) -> tuple[Rewrite, Rewrite]:
    """The core finds the push module's class by its Objective-C name. With two different names nothing fails to build:
    the push opt-out and the notification permission just stop going with the push token. So one name for both."""
    return (
        Rewrite(r'NSClassFromString\("ClikgatePushExtras"\)', f'NSClassFromString("{name}")', 1),
        Rewrite(r"^@objc\(ClikgatePushExtras\)$", f"@objc({name})", 1),
    )


# The SDK's Engage helpers and its push module import the core only when they are modules of their own (Swift Package
# Manager); a pod compiles them all into one module with CLIKGATE_POD_SINGLE_MODULE set, as each package's podspec does.
TARGETS: dict[str, Target] = {
    "flutter": Target(
        package="flutter",
        ios_dir="flutter/ios",
        modules=("Clikgate", "ClikgateEngage", "ClikgatePush"),
        podspec="ios/Clikgate.podspec",
        rewrites=(_objc_class_name("ClikgateFlutterSDK"), *_push_extras_name("ClikgateFlutterPushExtras")),
    ),
    "react-native": Target(
        package="react-native",
        ios_dir="react-native/ios",
        modules=("Clikgate", "ClikgateEngage", "ClikgatePush"),
        podspec="ios/Clikgate.podspec",
        rewrites=(_objc_class_name("ClikgateReactNativeSDK"), *_push_extras_name("ClikgateReactNativePushExtras")),
    ),
    # The in-app messages add-on, compiled into @clikgate/react-native-engage's module. It reaches the SDK (and its
    # Engage helpers) in @clikgate/react-native's module.
    "react-native-engage": Target(
        package="react-native-engage",
        ios_dir="react-native-engage/ios",
        modules=("ClikgateMessages",),
        podspec="ios/ClikgateEngage.podspec",
        rewrites=(
            Rewrite(r"^(@_spi\(\w+\) )*import Clikgate$", r"\1import ClikgateReactNative", 3),
            Rewrite(r"^#if canImport\(ClikgateEngage\)\nimport ClikgateEngage\n#endif\n", "", 1),
        ),
    ),
    # The Question and Reveal blocks, compiled into @clikgate/react-native-engage-blocks's module. They reach the
    # in-app messages add-on in @clikgate/react-native-engage's module.
    "react-native-engage-blocks": Target(
        package="react-native-engage-blocks",
        ios_dir="react-native-engage-blocks/ios",
        modules=("ClikgateEngageBlocks",),
        podspec="ios/ClikgateEngageBlocks.podspec",
        rewrites=(Rewrite(r"^(@_spi\(\w+\) )*import ClikgateMessages$", r"\1import ClikgateReactNativeEngage", 6),),
    ),
    # The rich push add-on's app part (with the shared folder, calls and checks of its service module, which it is built
    # on), compiled into @clikgate/react-native-rich-push's module. It reaches the SDK in @clikgate/react-native's
    # module. The notification service and content extensions are targets the app adds itself (README).
    "react-native-rich-push": Target(
        package="react-native-rich-push",
        ios_dir="react-native-rich-push/ios",
        modules=("ClikgateRichPush", "ClikgateRichPushService"),
        podspec="ios/Sources/ClikgateRichPush/ClikgateRichPush.swift",
        name="ClikgateRichPush",
        rewrites=(
            Rewrite(r"^(@_spi\(\w+\) )*import Clikgate$", r"\1import ClikgateReactNative", 3),
            Rewrite(r"^@_spi\(ClikgateRichPush\) import ClikgateRichPushService\n", "", 2),
        ),
    ),
    # The same for the Flutter plugin clikgate_rich_push, on the SDK in clikgate_flutter's module.
    "flutter_rich_push": Target(
        package="flutter_rich_push",
        ios_dir="flutter_rich_push/ios",
        modules=("ClikgateRichPush", "ClikgateRichPushService"),
        podspec="ios/Sources/ClikgateRichPush/ClikgateRichPush.swift",
        name="ClikgateRichPush",
        rewrites=(
            Rewrite(r"^(@_spi\(\w+\) )*import Clikgate$", r"\1import clikgate_flutter", 3),
            Rewrite(r"^@_spi\(ClikgateRichPush\) import ClikgateRichPushService\n", "", 2),
        ),
    ),
    # The guidance add-on, compiled into @clikgate/react-native-engage-guidance's module. It reaches the SDK in
    # @clikgate/react-native's module and the in-app messages add-on in @clikgate/react-native-engage's module.
    "react-native-engage-guidance": Target(
        package="react-native-engage-guidance",
        ios_dir="react-native-engage-guidance/ios",
        modules=("ClikgateGuidance",),
        podspec="ios/Sources/ClikgateGuidance/ClikgateGuidance.swift",
        name="ClikgateGuidance",
        rewrites=(
            Rewrite(r"^(@_spi\(\w+\) )*import Clikgate$", r"\1import ClikgateReactNative", 3),
            Rewrite(r"^((?:@_spi\(\w+\) )*)import ClikgateMessages$", r"\1import ClikgateReactNativeEngage", 1),
        ),
    ),
}


class BundleError(Exception):
    pass


def pod_version(podspec: str) -> str:
    text = (ROOT / podspec).read_text()
    found = re.search(r"^\s*s\.version\s*=\s*'([^']+)'", text, re.M)
    if not found:
        raise BundleError(f"{podspec}: no s.version")
    return found.group(1)


def pod_name(podspec: str) -> str:
    text = (ROOT / podspec).read_text()
    found = re.search(r"^\s*s\.name\s*=\s*'([^']+)'", text, re.M)
    if not found:
        raise BundleError(f"{podspec}: no s.name")
    return found.group(1)


def version_line(target: Target) -> str:
    """`<name> <version>`: of the native pod, or of an add-on that has no pod (its `public static let version`)."""
    if not target.name:
        return f"{pod_name(target.podspec)} {pod_version(target.podspec)}"
    found = re.findall(r'^\s*public static let version = "([^"]+)"', (ROOT / target.podspec).read_text(), re.M)
    if len(found) != 1:
        raise BundleError(f"{target.podspec}: expected one `public static let version`, found {len(found)}")
    return f"{target.name} {found[0]}"


def source_files(target: Target) -> list[Path]:
    files: list[Path] = []
    for module in target.modules:
        base = SOURCES / module
        if not base.is_dir():
            raise BundleError(f"ios/Sources/{module} does not exist")
        files += sorted(p for p in base.rglob("*") if p.is_file() and p.name != ".DS_Store")
    return files


def write_bundle(target: Target, dest: Path) -> None:
    """Writes the copy of one package into dest (the BundledSDK folder), which must not exist."""
    dest.mkdir(parents=True)
    hits = [0] * len(target.rewrites)
    for src in source_files(target):
        rel = src.relative_to(SOURCES)
        out = dest / rel
        out.parent.mkdir(parents=True, exist_ok=True)
        if src.suffix != ".swift":
            shutil.copyfile(src, out)
            continue
        text = src.read_text()
        for i, rule in enumerate(target.rewrites):
            text, n = re.subn(rule.pattern, rule.replacement, text, flags=re.M)
            hits[i] += n
        out.write_text(text)
    for rule, n in zip(target.rewrites, hits):
        if n != rule.count:
            raise BundleError(
                f"{target.package}: the rewrite {rule.pattern!r} matched {n} times in ios/Sources, expected "
                f"{rule.count}. Check that the copy still builds the way TARGETS in scripts/bundle_ios_sdk.py says, "
                "then update the count."
            )
    (dest / "VERSION").write_text(
        f"{version_line(target)}\n"
        "Generated from ios/Sources by scripts/bundle_ios_sdk.py in the clikgate-mobile-sdk repository. Do not edit.\n"
    )


def dest_of(target: Target) -> Path:
    return ROOT / target.ios_dir / BUNDLE_DIR


def generate(target: Target) -> None:
    dest = dest_of(target)
    if dest.exists():
        shutil.rmtree(dest)
    write_bundle(target, dest)


def differences(a: Path, b: Path, rel: str = "") -> list[str]:
    """Files that differ, or exist on one side only, between two folders."""
    out: list[str] = []
    cmp = filecmp.dircmp(a, b, ignore=[".DS_Store"])
    out += [f"{rel}{n} (missing from the copy)" for n in cmp.left_only]
    out += [f"{rel}{n} (not generated: remove it)" for n in cmp.right_only]
    for name in cmp.common_files:
        if (a / name).read_bytes() != (b / name).read_bytes():
            out.append(f"{rel}{name} (differs)")
    out += [f"{rel}{n} (file and folder)" for n in cmp.common_funny]
    for name in cmp.common_dirs:
        out += differences(a / name, b / name, f"{rel}{name}/")
    return out


def check(target: Target) -> list[str]:
    dest = dest_of(target)
    with tempfile.TemporaryDirectory() as tmp:
        fresh = Path(tmp) / BUNDLE_DIR
        write_bundle(target, fresh)
        if not dest.is_dir():
            return [f"{target.ios_dir}/{BUNDLE_DIR} is missing"]
        return [f"{target.ios_dir}/{BUNDLE_DIR}/{d}" for d in differences(fresh, dest)]


def expected_files(target: Target) -> list[str]:
    """The copy's files, relative to the package folder."""
    dest = dest_of(target)
    pkg = ROOT / target.package
    return sorted(str(p.relative_to(pkg)) for p in dest.rglob("*") if p.is_file() and p.name != ".DS_Store")


def expect_in_list(target: Target, listed: set[str]) -> list[str]:
    missing = [f for f in expected_files(target) if f not in listed]
    if not expected_files(target):
        return [f"{target.ios_dir}/{BUNDLE_DIR} is empty or missing"]
    return missing


# The native SDK's own pods. An app of the Flutter plugin or of the React Native packages needs none of them.
NATIVE_PODS = ("Clikgate", "ClikgateEngage", "ClikgateEngageBlocks", "ClikgateNotificationService")


def podfile_lock_pods(text: str) -> tuple[set[str], dict[str, list[str]]]:
    """The pods a Podfile.lock installed (root names), and the pods each spec repo gave."""
    pods: set[str] = set()
    repos: dict[str, list[str]] = {}
    section = None
    repo = None
    for line in text.splitlines():
        if line and not line.startswith(" "):
            section = line.rstrip(":")
            continue
        if section == "PODS":
            found = re.match(r"^  - \"?([^ /\"(]+)", line)
            if found:
                pods.add(found.group(1))
        elif section == "SPEC REPOS":
            found = re.match(r"^  \"?([^\"]+?)\"?:$", line)
            if found:
                repo = found.group(1)
                repos[repo] = []
            found = re.match(r"^    - \"?([^ /\"]+)", line)
            if found and repo:
                repos[repo].append(found.group(1))
    return pods, repos


def check_podfile_lock(path: str, expected: list[str]) -> list[str]:
    text = Path(path).read_text()
    pods, repos = podfile_lock_pods(text)
    problems = [f"{path}: has the pod {p}; the package's own pod carries it" for p in NATIVE_PODS if p in pods]
    problems += [f"{path}: has no pod {p}" for p in expected if p not in pods]
    for repo, names in repos.items():
        clikgate = [n for n in names if n.lower().startswith("clikgate")]
        if clikgate:
            problems.append(f"{path}: took {', '.join(clikgate)} from the pod repo {repo}")
    if not pods:
        problems.append(f"{path}: no PODS section")
    return problems


SELF_TEST_LOCK = """PODS:
  - clikgate_flutter (2.1.8):
    - Flutter
  - Flutter (1.0.0)
  - "Firebase/CoreOnly (12.2.0)"
%s
DEPENDENCIES:
  - clikgate_flutter (from `.symlinks/plugins/clikgate_flutter/ios`)

SPEC REPOS:
  trunk:
    - Firebase
%s
EXTERNAL SOURCES:
  clikgate_flutter:
    :path: ".symlinks/plugins/clikgate_flutter/ios"
"""


def push_extras_problems(bundle: Path) -> list[str]:
    """Whether the copy's core looks for the very Objective-C name its push module has, and not the SDK's own."""
    text = "\n".join(p.read_text() for p in sorted(bundle.rglob("*.swift")))
    wanted = re.findall(r'NSClassFromString\("(\w*PushExtras)"\)', text)
    declared = re.findall(r"^@objc\((\w*PushExtras)\)", text, re.M)
    if len(wanted) != 1 or len(declared) != 1:
        return [f"the core looks up {wanted}, the push module declares {declared}: expected one of each"]
    if wanted != declared:
        return [f"the core looks up {wanted[0]}, the push module is {declared[0]}"]
    if wanted[0] == "ClikgatePushExtras":
        return ["the push module has no name of its own"]
    return []


def self_test() -> int:
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        lock = Path(tmp) / "Podfile.lock"
        cases = [
            ("clean", SELF_TEST_LOCK % ("", ""), ["clikgate_flutter"], 0),
            ("pod from trunk", SELF_TEST_LOCK % ("  - Clikgate (2.1.7)\n", "    - Clikgate\n"), ["clikgate_flutter"], 2),
            ("pod from a path", SELF_TEST_LOCK % ("  - ClikgateEngage (1.0.0):\n    - Clikgate (>= 2.1.8)\n", ""),
             ["clikgate_flutter"], 1),
            ("subspec", SELF_TEST_LOCK % ("  - Clikgate/Core (2.1.7)\n", ""), ["clikgate_flutter"], 1),
            ("package pod missing", SELF_TEST_LOCK % ("", ""), ["clikgate-react-native"], 1),
        ]
        for name, text, expected, count in cases:
            lock.write_text(text)
            found = check_podfile_lock(str(lock), expected)
            if len(found) != count:
                failures.append(f"{name}: {len(found)} finding(s), expected {count}: {found}")
    for target in TARGETS.values():
        broken = replace(target, rewrites=target.rewrites + (Rewrite(r"^this line is in no source$", "", 1),))
        with tempfile.TemporaryDirectory() as tmp:
            try:
                write_bundle(broken, Path(tmp) / BUNDLE_DIR)
                failures.append(f"{target.package}: a rewrite that matches nothing was not refused")
            except BundleError:
                pass
    names = set()
    for package in ("flutter", "react-native"):
        target = TARGETS[package]
        with tempfile.TemporaryDirectory() as tmp:
            bundle = Path(tmp) / BUNDLE_DIR
            write_bundle(target, bundle)
            failures += [f"{package}: {p}" for p in push_extras_problems(bundle)]
            push = bundle / "ClikgatePush" / "ClikgatePush.swift"
            text = push.read_text()
            names.update(re.findall(r"^@objc\((\w*PushExtras)\)", text, re.M))
            push.write_text(re.sub(r"^@objc\(\w*PushExtras\)", "@objc(OtherPushExtras)", text, flags=re.M))
            if not push_extras_problems(bundle):
                failures.append(f"{package}: two different names of the push module's class were not found")
        # With either of the two places gone from the sources, the copy is refused
        for rule in _push_extras_name("X"):
            changed = replace(target, rewrites=(Rewrite(rule.pattern, "", 1),) + target.rewrites)
            with tempfile.TemporaryDirectory() as tmp:
                try:
                    write_bundle(changed, Path(tmp) / BUNDLE_DIR)
                    failures.append(f"{package}: a missing push module name was not refused ({rule.pattern})")
                except BundleError:
                    pass
    if len(names) != 2:
        failures.append(f"the Flutter and React Native copies share a push module name: {sorted(names)}")
    if failures:
        print("bundle_ios_sdk self-test failed:")
        for f in failures:
            print(f"  {f}")
        return 1
    print("bundle_ios_sdk self-test: ok")
    return 0


def main(argv: list[str]) -> int:
    mode = "write"
    args = list(argv)
    if args and args[0] in ("--check", "--expect-in-npm-pack", "--expect-in-pub", "--check-podfile-lock", "--self-test"):
        mode = args.pop(0)
    try:
        if mode == "--self-test":
            return self_test()
        if mode == "--check-podfile-lock":
            if len(args) < 2:
                print(__doc__, file=sys.stderr)
                return 2
            problems = check_podfile_lock(args[0], args[1:])
            if problems:
                print("The CocoaPods install used the native SDK's pods:")
                for p in problems:
                    print(f"  {p}")
                return 1
            print(f"{args[0]}: no native Clikgate pod, from a pod repo or a path; has {', '.join(args[1:])}")
            return 0
        if mode == "--expect-in-npm-pack":
            if len(args) != 1 or args[0] not in TARGETS:
                print(__doc__, file=sys.stderr)
                return 2
            target = TARGETS[args[0]]
            packs = json.load(sys.stdin)
            listed = {f["path"] for pack in packs for f in pack.get("files", [])}
            missing = expect_in_list(target, listed)
            what = "npm package"
        elif mode == "--expect-in-pub":
            if len(args) != 1 or args[0] not in TARGETS:
                print(__doc__, file=sys.stderr)
                return 2
            sys.path.insert(0, str(ROOT / "scripts"))
            from scan_release_packages import pub_files  # the same file list the release scan reads

            target = TARGETS[args[0]]
            base = (ROOT / target.package).resolve()
            listed = {str(f.resolve().relative_to(base)) for f in pub_files(base)}
            missing = expect_in_list(target, listed)
            what = "pub package"
        else:
            names = args or list(TARGETS)
            unknown = [n for n in names if n not in TARGETS]
            if unknown:
                print(f"unknown package: {', '.join(unknown)} (known: {', '.join(TARGETS)})", file=sys.stderr)
                return 2
            if mode == "write":
                for name in names:
                    generate(TARGETS[name])
                    print(f"wrote {TARGETS[name].ios_dir}/{BUNDLE_DIR} ({len(expected_files(TARGETS[name]))} files)")
                return 0
            problems = [p for name in names for p in check(TARGETS[name])]
            if problems:
                print("The bundled iOS SDK differs from ios/Sources. Run scripts/bundle_ios_sdk.py and commit:")
                for p in problems:
                    print(f"  {p}")
                return 1
            print(f"bundled iOS SDK matches ios/Sources: {', '.join(names)}")
            return 0
        if missing:
            print(f"The {what} lacks files of the bundled iOS SDK:")
            for m in missing[:50]:
                print(f"  {m}")
            return 1
        print(f"the {what} has the bundled iOS SDK ({len(expected_files(target))} files)")
        return 0
    except BundleError as e:
        print(f"bundle_ios_sdk: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
