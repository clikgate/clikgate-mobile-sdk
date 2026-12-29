#!/usr/bin/env python3
"""
Scans release packages for things that must not ship: TODO / FIXME notes,
internal-document references, internal or staff URLs and hosts, local paths, staff-only references
and debug code. Exits 1 when anything is found, so a release job fails before it publishes.

    python3 scripts/scan_release_packages.py PATH...            # .aar .jar .zip .tgz .tar.gz files, or directories
    python3 scripts/scan_release_packages.py --pub flutter      # the files `dart pub publish` would upload
    python3 scripts/scan_release_packages.py --npm react-native # the files `npm pack` would include
    python3 scripts/scan_release_packages.py --pod ios          # the CocoaPods source zip's files (ios.yml)
    python3 scripts/scan_release_packages.py --spm              # the SPM mirror's files (scripts/spm_mirror.py)
    python3 scripts/scan_release_packages.py --cli cli          # the setup command's npm package (dist/cli.cjs bundle)

Archives are opened recursively (an AAR's classes.jar, an XCFramework zip). Text entries are checked
against every rule; binary entries (class files, Mach-O, .so) through their printable strings,
against every rule but the debug-code ones. Matching, scoring and attribution logic stays on the
server; this scan only keeps notes, internal references and debug code out of what customers get.

One word is allowed in compiled code and nowhere else: `Coordinator`, in exactly this spelling (see
COMPILED_ONLY_WORD). `python3 scripts/scan_release_packages.py --self-test` proves the rule: the word is still
caught in sources, docs and every other text file, and every other spelling of it is still caught in binaries.

The setup command (--cli) is one esbuild bundle. Two exact rules apply to it, and only to it:
  * Third-party code: esbuild starts every bundled module with a `// <path>` line at column 0. A section that
    starts with `// node_modules/<package>/` and runs to the next such marker is a bundled dependency (yaml,
    plist, diff, ...): it isn't ours to edit, so it isn't scanned. Our own sections (`// src/...`) and the
    esbuild helpers before the first marker are.
  * CLI_ALLOWED_LINES: exact lines of the code the setup command writes into the customer's own app.
"""

from __future__ import annotations

import argparse
import io
import json
import re
import subprocess
import sys
import tarfile
import zipfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

I = re.IGNORECASE
RULES: list[tuple[str, re.Pattern[str], bool]] = [
    # (name, pattern, applies to binary strings too)
    ("note", re.compile(r"\b(TODO|FIXME|XXX|HACK)\b"), True),
    ("internal doc", re.compile(
        r"API_CONTRACT|SDK_BEHAVIOUR|PLATFORM_CHANNEL|DECISIONS\.md|RELEASING\.md|PROGRESS\.md|docs/spec"
        r"|backend contract|\bspec (v3|0\.\d|1?\d+[A-Z]?\.\d|section)|\bchange[ _-]?\d{2}(?!\d)|\bC[12]\d-[A-Z]\d", I), True),
    ("internal code", re.compile(
        r"\b(KC|ST|TS|DB|X|EX|RF|R|S)\.[A-Z]?\d+\b|owner decision|judge?ment call|\bowner,? 20\d{2}\b"), False),
    ("private repository", re.compile(
        r"\.\./clikgate_api|clikgate_api/|clikgate_frontend|clikgate_website|clikgate[-_]sdk[-_]internal"), True),
    ("internal host", re.compile(
        r"localhost|127\.0\.0\.1|10\.0\.2\.2|0\.0\.0\.0|ngrok"
        r"|(staff|admin|console|staging|internal)\.clikgate\.|/v1/staff\b", I), True),
    ("local path", re.compile(r"/Users/[A-Za-z]|/home/runner|/private/tmp|scratchpad|C:\\\\Users", I), True),
    ("staff only", re.compile(r"\bstaff\b|\bdistyla\b|\bdstl\.ng\b|\bcoordinator\b|owner (item|action)s?\b", I), True),
    ("debug code", re.compile(
        r"console\.log\(|\bdebugger;|System\.out\.print|\.printStackTrace\(\)|\bdebugPrint\(|\bNSLog\("
        r"|(^|[^\w.])print\(|(^|[^\w.])dump\("), False),
]

# The deep-link handler the setup command adds to the customer's app (cli/src/edit/source.ts) logs the link so
# the developer sees it arrive when testing the first link, next to a comment telling them to open the right
# screen instead. It runs in their app, not in the CLI, and is theirs to change. Exact text as bundled.
CLI_ALLOWED_LINES = {
    "\"      console.log('Clikgate deep link', link.path);\",",
    '`${unit}print("Clikgate deep link:", link.path ?? "/")`,',
}
VENDOR_MARKER = re.compile(r"^// (node_modules|src)/")

# Clikgate Engage for Flutter refuses plain http except to the phone itself (its loopback address or the name
# localhost), so a developer can point apiBaseUrl at a server on their own machine. The rule has to name localhost
# to allow it; it names no host of ours. Exactly these two lines of that one file pass the "internal host" rule
# (the doc line and the check); the same word anywhere else, in this file or any other, is still a finding.
LOOPBACK_ALLOWED = {
    ("pub:flutter_engage/lib/src/assets/transport.dart", "/// - `https` only. Plain `http` goes only to the phone itself, by its loopback address or the name `localhost`: a"),
    ("pub:flutter_engage/lib/src/assets/transport.dart", "(host == 'localhost' || host == 'localhost.' || (InternetAddress.tryParse(host)?.isLoopback ?? false)));"),
}

# The same rule in the other SDKs: an API address must be https, and plain http goes only to the device itself, so
# the check has to name the loopback host. The iOS SDK also names the loopback address as a proxy that answers
# nothing, for a session that may not follow a redirect. None of these lines names a host of ours. Exactly these
# lines of these files pass the "internal host" rule; the same words anywhere else are still a finding.
_IOS_NO_REDIRECT = (
    'configuration.connectionProxyDictionary = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 9,',
    '"HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": 9]',
)
LOOPBACK_ALLOWED |= {
    (where, line)
    for where in ("pod:Sources/Clikgate/Public/Clikgate.swift", "spm:Sources/Clikgate/Public/Clikgate.swift",
                  "pub:flutter/ios/BundledSDK/Clikgate/Public/Clikgate.swift",
                  "npm:react-native/ios/BundledSDK/Clikgate/Public/Clikgate.swift")
    for line in _IOS_NO_REDIRECT
} | {
    ("pub:flutter/lib/src/engage/client.dart",
     r"(host == 'localhost' || host == '::1' || RegExp(r'^127(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$').hasMatch(host)));"),
    ("npm:react-native/src/engage/client.ts",
     r"!/^http:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?(\/|$)/i.test("),
    ("npm:react-native/lib/module/engage/client.js",
     r"if (!/^https:\/\//i.test(url) && !(typeof __DEV__ !== 'undefined' && __DEV__) && "
     r"!/^http:\/\/(localhost|127\.\d+\.\d+\.\d+|\[::1\])(:\d+)?(\/|$)/i.test(url)) {"),
}
# The Android SDK's files are scanned inside its archives, whose paths depend on where the scan is run from, so
# these are told by the end of the path: the one source line, and the one word it leaves in the one compiled class.
LOOPBACK_ALLOWED_IN_ARCHIVES = {
    ("clikgate-sources.jar!main/com/clikgate/internal/Http.kt",
     r'return host == "localhost" || host == "::1" || Regex("127(\\.\\d{1,3}){3}").matches(host) ||', False),
    ("clikgate-release.aar!classes.jar!com/clikgate/internal/HttpKt.class", "localhost", True),
}
# The release jobs scan the same files under other names (the CocoaPods zip, the mirror's directory, a package
# scanned from inside its own directory), so the lines above are also told by the end of the path.
LOOPBACK_ALLOWED_IN_ARCHIVES |= {
    (end, line, False)
    for end in ("Sources/Clikgate/Public/Clikgate.swift", "ios/BundledSDK/Clikgate/Public/Clikgate.swift")
    for line in _IOS_NO_REDIRECT
} | {
    ("npm:/" + where.split("/", 1)[1], line, False)
    for where, line in LOOPBACK_ALLOWED if where.startswith("npm:react-native/") and "BundledSDK" not in where
}
# The setup command's --api-url follows the same rule. Exact lines of its bundle, as esbuild writes them.
CLI_LOOPBACK_LINES = {
    'const local = url !== void 0 && ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname);',
    'throw new UsageError("--api-url must be an https address (http only for localhost)");',
    'const local = ["localhost", "127.0.0.1", "[::1]"].includes(host);',
}

# SwiftUI requires every `UIViewRepresentable` to have a type named `Coordinator` (it is the protocol's associated
# type), and a compiled binary keeps that name in its reflection data whether or not the code uses one. It is the
# system's word, not ours, and it can't be renamed or left out. So the "staff only" rule lets the exact word
# `Coordinator` pass (this spelling only, never `coordinator` or `COORDINATOR`) in compiled code, and only there:
# a Mach-O object or library (an XCFramework's binary), an ELF library (.so), a Java class file (an AAR's classes),
# and a static library or a universal binary made of nothing but those. Compiled code is told by what the file
# is (see `is_compiled`), never by its name. Everywhere else (sources, headers, docs, property lists, module
# interfaces and any other text or data file, inside archives too) the word is still a finding.
COMPILED_ONLY_WORD = "Coordinator"
OBJECT_MAGIC = (
    b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xfe\xed\xfa\xce",  # Mach-O, 64 and 32 bit
    b"\x7fELF",  # an ELF library or executable
)
UNIVERSAL_MAGIC = (b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf")  # a Java class file starts like the first
STATIC_LIBRARY_MAGIC = b"!<arch>\n"
STATIC_LIBRARY_INDEX = {"/", "//", "/SYM64/", "__.SYMDEF", "__.SYMDEF SORTED", "__.SYMDEF_64", "__.SYMDEF_64 SORTED"}

TEXT_SUFFIXES = {
    ".kt", ".java", ".swift", ".m", ".mm", ".h", ".c", ".cpp", ".dart", ".ts", ".tsx", ".js", ".mjs", ".cjs",
    ".json", ".xml", ".plist", ".xcprivacy", ".md", ".txt", ".yaml", ".yml", ".gradle", ".kts", ".pro",
    ".podspec", ".rb", ".swiftinterface", ".modulemap", ".properties", ".map", ".d.ts", ".sh", ".cfg",
}
TEXT_NAMES = {"LICENSE", "NOTICE", "Podfile", "Package.swift", "CMakeLists.txt", "proguard.txt", "R.txt"}
ARCHIVE_SUFFIXES = (".aar", ".jar", ".zip", ".tgz", ".tar.gz", ".xcframework.zip")
SKIP_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".webp", ".ttf", ".otf", ".car", ".nib"}
STRINGS = re.compile(rb"[\x20-\x7e]{6,}")


@dataclass
class Finding:
    where: str
    line: int
    rule: str
    text: str


findings: list[Finding] = []
scanned = 0


def is_text(name: str) -> bool:
    n = name.rsplit("/", 1)[-1]
    return n in TEXT_NAMES or any(n.endswith(s) for s in TEXT_SUFFIXES)


def static_library_members(data: bytes) -> list[tuple[str, bytes]] | None:
    """The members of a static library (an `ar` archive) as (name, content), or None when it can't be read."""
    members = []
    pos = len(STATIC_LIBRARY_MAGIC)
    while pos < len(data):
        header = data[pos:pos + 60]
        if len(header) < 60 or header[58:60] != b"`\n":
            return None
        try:
            name = header[:16].decode("ascii").rstrip()
            size = int(header[48:58].decode("ascii").strip())
        except ValueError:
            return None
        body = data[pos + 60:pos + 60 + size]
        if len(body) < size:
            return None
        if name.startswith("#1/"):  # the name is longer than the header's field: it starts the content
            try:
                length = int(name[3:])
            except ValueError:
                return None
            name, body = body[:length].rstrip(b"\x00").decode("ascii", "replace"), body[length:]
        members.append((name.rstrip("/") if name not in STATIC_LIBRARY_INDEX else name, body))
        pos += 60 + size + (size & 1)
    return members


def is_compiled(data: bytes) -> bool:
    """
    True when `data` is compiled code and nothing else: a Mach-O object or library, an ELF library, a Java class
    file, a universal binary whose every slice is compiled code, or a static library whose every member is (beside
    the library's own index).
    """
    magic = data[:4]
    if magic in OBJECT_MAGIC:
        return True
    if magic in UNIVERSAL_MAGIC:
        count = int.from_bytes(data[4:8], "big")
        if magic == UNIVERSAL_MAGIC[0] and count >= 45:
            return True  # a class file: its version number stands where a universal binary counts its slices
        entry = 20 if magic == UNIVERSAL_MAGIC[0] else 32
        if count == 0 or len(data) < 8 + count * entry:
            return False
        for i in range(count):
            arch = data[8 + i * entry:8 + (i + 1) * entry]
            width = 4 if entry == 20 else 8
            offset = int.from_bytes(arch[8:8 + width], "big")
            size = int.from_bytes(arch[8 + width:8 + 2 * width], "big")
            # A slice lies after the list of slices, inside the file (so it is always smaller than the file)
            if size == 0 or offset < 8 + count * entry or offset + size > len(data) or not is_compiled(data[offset:offset + size]):
                return False
        return True
    if data.startswith(STATIC_LIBRARY_MAGIC):
        members = static_library_members(data)
        if not members:
            return False
        return all(name in STATIC_LIBRARY_INDEX or body[:4] in OBJECT_MAGIC for name, body in members)
    return False


def scan_text(where: str, text: str, binary: bool, compiled: bool = False) -> None:
    """`binary`: the printable strings of a file that isn't text. `compiled`: that file is compiled code."""
    for no, line in enumerate(text.splitlines(), 1):
        if not binary and (where, line.strip()) in LOOPBACK_ALLOWED:
            continue
        if any(where.endswith(end) and line.strip() == allowed and binary == in_binary
               for end, allowed, in_binary in LOOPBACK_ALLOWED_IN_ARCHIVES):
            continue
        for rule, pat, in_binary in RULES:
            if binary and not in_binary:
                continue
            if compiled and rule == "staff only":
                # In compiled code the one allowed word doesn't count; everything else the rule finds does
                found = any(m.group(0) != COMPILED_ONLY_WORD for m in pat.finditer(line))
            else:
                found = pat.search(line) is not None
            if found:
                findings.append(Finding(where, no, rule, line.strip()[:160]))


def scan_bytes(where: str, data: bytes) -> None:
    global scanned
    scanned += 1
    name = where.rsplit("!", 1)[-1]
    lower = name.lower()
    if any(lower.endswith(s) for s in ARCHIVE_SUFFIXES):
        return scan_archive(where, data)
    if any(lower.endswith(s) for s in SKIP_SUFFIXES):
        return
    if is_text(name):
        try:
            return scan_text(where, data.decode("utf-8"), binary=False)
        except UnicodeDecodeError:
            pass
    strings = "\n".join(s.decode("ascii") for s in STRINGS.findall(data))
    scan_text(where, strings, binary=True, compiled=is_compiled(data))


def scan_archive(where: str, data: bytes) -> None:
    buf = io.BytesIO(data)
    if zipfile.is_zipfile(buf):
        with zipfile.ZipFile(buf) as z:
            for info in z.infolist():
                if not info.is_dir():
                    scan_bytes(f"{where}!{info.filename}", z.read(info))
        return
    buf.seek(0)
    try:
        with tarfile.open(fileobj=buf, mode="r:*") as t:
            for m in t.getmembers():
                f = t.extractfile(m) if m.isfile() else None
                if f is not None:
                    scan_bytes(f"{where}!{m.name}", f.read())
    except tarfile.TarError:
        sys.exit(f"error: {where} is not a zip or tar archive")


def scan_path(path: Path, label: str | None = None) -> None:
    if path.is_dir():
        for p in sorted(path.rglob("*")):
            if p.is_file():
                scan_bytes(str(p.relative_to(ROOT) if p.is_relative_to(ROOT) else p), p.read_bytes())
    elif path.is_file():
        scan_bytes(label or str(path), path.read_bytes())
    else:
        sys.exit(f"error: {path} doesn't exist")


def scan_cli(directory: Path) -> None:
    """The setup command's npm package; dist/cli.cjs without its bundled dependencies (module docstring)."""
    global scanned
    for f in npm_files(directory):
        label = f"npm:{directory.name}/{f.relative_to(directory)}"
        if f.name != "cli.cjs":
            scan_path(f, label)
            continue
        scanned += 1
        vendored = False
        for no, line in enumerate(f.read_text().splitlines(), 1):
            m = VENDOR_MARKER.match(line)
            if m:
                vendored = m.group(1) == "node_modules"
            if vendored or line.strip() in CLI_ALLOWED_LINES or line.strip() in CLI_LOOPBACK_LINES:
                continue
            for rule, pat, _ in RULES:
                if pat.search(line):
                    findings.append(Finding(label, no, rule, line.strip()[:160]))


def git_files(directory: Path, extra_excludes: list[str]) -> list[Path]:
    cmd = ["git", "-C", str(directory), "ls-files", "-co", "--exclude-standard", "--full-name"]
    for e in extra_excludes:
        cmd.append(f"--exclude-per-directory={e}")
    cmd += ["--", "."]
    out = subprocess.run(cmd, check=True, capture_output=True, text=True).stdout.splitlines()
    top = Path(subprocess.run(["git", "-C", str(directory), "rev-parse", "--show-toplevel"],
                              check=True, capture_output=True, text=True).stdout.strip())
    return [top / f for f in out]


def pub_files(directory: Path) -> list[Path]:
    """What `dart pub publish` uploads: files not ignored by .gitignore nor .pubignore (each read per directory,
    so anchored patterns work), no dotfiles."""
    files = set(git_files(directory, []))
    if any(directory.rglob(".pubignore")):
        out = subprocess.run(["git", "-C", str(directory), "ls-files", "-co", "--full-name",
                              "--exclude-per-directory=.pubignore", "--", "."],
                             check=True, capture_output=True, text=True).stdout.splitlines()
        top = Path(subprocess.run(["git", "-C", str(directory), "rev-parse", "--show-toplevel"],
                                  check=True, capture_output=True, text=True).stdout.strip())
        files &= {top / f for f in out}
        # `ls-files -c` lists tracked files whatever the excludes say; take out the tracked files .pubignore drops
        ignored = subprocess.run(["git", "-C", str(directory), "ls-files", "-ci", "--full-name",
                                  "--exclude-per-directory=.pubignore", "--", "."],
                                 check=True, capture_output=True, text=True).stdout.splitlines()
        files -= {top / f for f in ignored}
    root = directory.resolve()
    keep = []
    for f in sorted(files):
        rel = f.resolve().relative_to(root)
        if any(part.startswith(".") for part in rel.parts) or not f.is_file():
            continue
        keep.append(f)
    return keep


def npm_files(directory: Path) -> list[Path]:
    """What `npm pack` includes (scripts not run)."""
    out = subprocess.run(["npm", "pack", "--dry-run", "--json", "--ignore-scripts"], cwd=directory,
                         check=True, capture_output=True, text=True).stdout
    return [directory / f["path"] for f in json.loads(out)[0]["files"]]


def pod_files(directory: Path) -> list[Path]:
    """The CocoaPods source zip of ios.yml (`zip -r ... <entries>`), from POD_ZIP_ENTRIES there."""
    workflow = (ROOT / ".github/workflows/ios.yml").read_text()
    m = re.search(r'zip -qry "[^"]+" ([^\n]+)', workflow)
    if not m:
        sys.exit("error: can't find the CocoaPods zip command in .github/workflows/ios.yml")
    out = []
    for entry in m.group(1).split():
        p = directory / entry
        out.extend(sorted(x for x in p.rglob("*") if x.is_file()) if p.is_dir() else [p])
    return out


def self_test() -> int:
    """Proves the one exception (COMPILED_ONLY_WORD) is as narrow as it says, and that the rules around it hold."""
    global scanned
    word = COMPILED_ONLY_WORD.encode()
    reflection = b"\x00MsgPlaceRepresentable\x00" + word + b"\x00makeUIView\x00"
    macho = b"\xcf\xfa\xed\xfe" + b"\x00" * 28 + reflection
    elf = b"\x7fELF" + b"\x00" * 28 + reflection
    java_class = b"\xca\xfe\xba\xbe" + (52).to_bytes(4, "big") + reflection

    def archive(entries: dict[str, bytes]) -> bytes:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            for name, data in entries.items():
                z.writestr(name, data)
        return buf.getvalue()

    def static_library(members: dict[str, bytes]) -> bytes:
        out = STATIC_LIBRARY_MAGIC
        for name, body in members.items():
            if len(name) > 16 or " " in name:  # as the system's own tools write a long name
                padded = name.encode() + b"\x00" * (-len(name) % 8 or 8)
                name, body = f"#1/{len(padded)}", padded + body
            out += f"{name:<16}{0:<12}{0:<6}{0:<6}{'100644':<8}{len(body):<10}`\n".encode() + body + (b"\n" if len(body) & 1 else b"")
        return out

    def universal(slices: list[bytes]) -> bytes:
        out = b"\xca\xfe\xba\xbe" + len(slices).to_bytes(4, "big")
        offset = 8 + 20 * len(slices)
        table = b""
        for part in slices:
            table += (0).to_bytes(8, "big") + offset.to_bytes(4, "big") + len(part).to_bytes(4, "big") + (0).to_bytes(4, "big")
            offset += len(part)
        return out + table + b"".join(slices)

    library = static_library({"__.SYMDEF SORTED": b"\x00" * 8, "ClikgateMessages.o": macho})

    def rules_found(name: str, data: bytes) -> set[str]:
        findings.clear()
        scan_bytes(name, data)
        found = {f.rule for f in findings}
        findings.clear()
        return found

    staff = "staff only"
    host = "internal host"
    transport = "pub:flutter_engage/lib/src/assets/transport.dart"
    loopback_lines = sorted(line for where, line in LOOPBACK_ALLOWED if where == transport)
    loopback = ("\n".join("    " + line for line in loopback_lines) + "\n").encode()
    binary = "ClikgateMessages.framework/ClikgateMessages"
    cases: list[tuple[str, str, bytes, set[str]]] = [
        # The word is still caught in sources, docs and every other text file
        ("a Swift source", "Sources/Place.swift", b"final class Coordinator {}\n", {staff}),
        ("a Kotlin source", "Place.kt", b"class Coordinator\n", {staff}),
        ("a doc", "docs/ios.md", b"Ask the Coordinator first.\n", {staff}),
        ("a text file", "NOTES.txt", b"Coordinator\n", {staff}),
        ("a module interface", "Clikgate.swiftinterface", b"public typealias Coordinator = Swift.Void\n", {staff}),
        ("a property list", "Info.plist", b"<string>Coordinator</string>\n", {staff}),
        ("a text file named like a library", "libnotes.so", b"Coordinator of the release\n", {staff}),
        ("a data file that isn't compiled code", "strings.bin", b"\x00\x01" + word + b"\x00", {staff}),
        ("a text file inside an archive", "Clikgate.xcframework.zip",
         archive({"Clikgate.xcframework/README.md": b"The Coordinator approves releases.\n"}), {staff}),
        ("a source jar", "clikgate-sources.jar", archive({"com/clikgate/Place.kt": b"class Coordinator\n"}), {staff}),
        ("a static library with something that isn't compiled code in it", binary,
         static_library({"ClikgateMessages.o": macho, "notes.txt": b"the Coordinator said so\n"}), {staff}),
        ("a universal binary with a slice that isn't compiled code", binary, universal([macho, b"Coordinator notes, as text"]), {staff}),
        ("a file that only starts like a universal binary", binary, b"\xca\xfe\xba\xbe" + b"\x00" * 28 + reflection, {staff}),
        ("a file that only starts like a static library", binary, STATIC_LIBRARY_MAGIC + reflection, {staff}),
        ("a file that names itself as its own slice", binary,
         b"\xca\xfe\xba\xbe" + (1).to_bytes(4, "big") + (0).to_bytes(8, "big") + (0).to_bytes(4, "big") + (28 + len(reflection)).to_bytes(4, "big")
         + (0).to_bytes(4, "big") + reflection, {staff}),
        # In compiled code only the exact word passes
        ("a Mach-O binary", binary, macho, set()),
        ("a static library of Mach-O objects (an XCFramework's device binary)", binary, library, set()),
        ("a universal static library (an XCFramework's simulator binary)", binary, universal([library, library]), set()),
        ("a universal Mach-O binary", binary, universal([macho, macho]), set()),
        ("an ELF library", "libclikgate.so", elf, set()),
        ("a class file in an AAR", "clikgate-release.aar", archive({"classes.jar": archive({"com/clikgate/Place.class": java_class})}), set()),
        ("a binary inside an XCFramework zip", "ClikgateMessages.xcframework.zip",
         archive({"ClikgateMessages.xcframework/ios-arm64/" + binary: library}), set()),
        ("another spelling in a binary", binary, macho + b"\x00coordinator\x00", {staff}),
        ("capitals in a binary", binary, macho + b"\x00COORDINATOR\x00", {staff}),
        ("the word beside another finding of the rule", binary, macho + b"\x00Coordinator for staff\x00", {staff}),
        ("every other word of the rule in a binary", binary, static_library({"ClikgateMessages.o": macho + b"\x00staff console\x00"}), {staff}),
        ("the other rules in a binary", binary, macho + b"\x00TODO remove this\x00", {"note"}),
        # The loopback exception: those exact lines of that one file only
        ("the allowed loopback lines", transport, loopback, set()),
        ("the allowed loopback lines in another file", "pub:flutter_engage/lib/src/other.dart", loopback, {host}),
        ("another localhost line in the same file", transport, b"const api = 'http://localhost:8000';\n", {host}),
        ("an allowed line with more on it", transport, loopback_lines[0].encode() + b" localhost:8000\n", {host}),
        ("the iOS no-redirect lines", "pod:Sources/Clikgate/Public/Clikgate.swift",
         ("\n".join(_IOS_NO_REDIRECT) + "\n").encode(), set()),
        ("the iOS no-redirect lines in the CocoaPods zip", "Clikgate-ios-2.3.0.zip",
         archive({"Sources/Clikgate/Public/Clikgate.swift": ("\n".join(_IOS_NO_REDIRECT) + "\n").encode()}), set()),
        ("the iOS no-redirect lines in another file of the zip", "Clikgate-ios-2.3.0.zip",
         archive({"Sources/Clikgate/Public/Other.swift": ("\n".join(_IOS_NO_REDIRECT) + "\n").encode()}), {host}),
        ("the iOS no-redirect lines in another file", "pod:Sources/Clikgate/Public/Other.swift",
         ("\n".join(_IOS_NO_REDIRECT) + "\n").encode(), {host}),
        ("the Android loopback word in its one class", "clikgate/build/outputs/aar/clikgate-release.aar",
         archive({"classes.jar": archive({"com/clikgate/internal/HttpKt.class": java_class + b"\x00localhost\x00"})}), set()),
        ("the Android loopback word in another class", "clikgate/build/outputs/aar/clikgate-release.aar",
         archive({"classes.jar": archive({"com/clikgate/internal/Other.class": java_class + b"\x00localhost\x00"})}), {host}),
        ("a localhost address in the Android class", "clikgate/build/outputs/aar/clikgate-release.aar",
         archive({"classes.jar": archive({"com/clikgate/internal/HttpKt.class": java_class + b"\x00http://localhost:8000\x00"})}), {host}),
    ]
    fails = []
    for what, name, data, expected in cases:
        got = rules_found(name, data)
        if got != expected:
            fails.append(f"{what} ({name}): expected {sorted(expected) or 'nothing'}, found {sorted(got) or 'nothing'}")
    scanned = 0
    if fails:
        print("scan_release_packages self-test failed:\n  " + "\n  ".join(fails))
        return 1
    print(f"scan_release_packages self-test passed ({len(cases)} checks)")
    return 0


def main() -> int:
    if sys.argv[1:] == ["--self-test"]:
        return self_test()
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("paths", nargs="*", type=Path)
    ap.add_argument("--pub", action="append", type=Path, default=[], help="a Dart package directory")
    ap.add_argument("--npm", action="append", type=Path, default=[], help="an npm package directory")
    ap.add_argument("--pod", action="append", type=Path, default=[], help="the iOS directory (CocoaPods source zip)")
    ap.add_argument("--spm", action="store_true", help="the SPM mirror's files (scripts/spm_mirror.py)")
    ap.add_argument("--cli", action="append", type=Path, default=[], help="the setup command's package directory")
    args = ap.parse_args()
    if not (args.paths or args.pub or args.npm or args.pod or args.spm or args.cli):
        ap.error("nothing to scan")

    for d in args.pub:
        for f in pub_files(d):
            scan_path(f, f"pub:{d.name}/{f.resolve().relative_to(d.resolve())}")
    for d in args.npm:
        for f in npm_files(d):
            scan_path(f, f"npm:{d.name}/{f.relative_to(d)}")
    for d in args.pod:
        for f in pod_files(d):
            scan_path(f, f"pod:{f.resolve().relative_to(d.resolve())}")
    if args.spm:
        sys.path.insert(0, str(ROOT / "scripts"))
        import spm_mirror
        for rel, src in spm_mirror.files().items():
            if isinstance(src, str):
                scan_bytes(f"spm:{rel}", src.encode())
            else:
                scan_path(src, f"spm:{rel}")
    for d in args.cli:
        scan_cli(d)
    for p in args.paths:
        scan_path(p)

    for f in findings:
        print(f"{f.where}:{f.line}: [{f.rule}] {f.text}")
    print(f"scanned {scanned} files: {len(findings)} finding(s)", file=sys.stderr)
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
