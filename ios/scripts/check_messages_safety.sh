#!/usr/bin/env bash
# Safety rules of the in-app message module, checked on its source (ios/Sources/ClikgateMessages), and of its
# Question and Reveal blocks (ios/Sources/ClikgateEngageBlocks), which draw inside its messages by the same rules.
#
#   ios/scripts/check_messages_safety.sh
#
# The module's guard turns anything that is *thrown* into a hidden message. It can't catch what stops a process
# outright, so the module's code may not contain it, and this check fails the build when it does:
#   - forced unwraps, `try!`, `as!`, implicitly unwrapped properties, `fatalError`, `precondition`, `assert`, `unowned`;
#   - the main thread waiting for background work (`.sync`, semaphores), or sleeping outside the fault-injection code;
#   - web views, script engines and anything else that could run downloaded content in the app (the system's in-app
#     browser, SafariServices, runs outside the app's process and is allowed);
#   - image libraries or any import outside the system frameworks and the core SDK;
#   - APIs that would need a new permission or a privacy-manifest reason the module doesn't declare
#     (camera, photos, location, notifications, tracking, UserDefaults, file dates, boot time);
#   - printing (the debug log goes through the module's logger);
#   - anything that names the person: a message call carries the SDK key, the SDK's version and the installation
#     id, never the core's other headers (the signed-in customer's identity token is one of them).
# And the other way round: nothing in the core SDK or its Engage features may know the message module exists.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$IOS_DIR" <<'PY'
import re
import sys
from pathlib import Path

ios = Path(sys.argv[1])
sources = sorted((ios / "Sources/ClikgateMessages").rglob("*.swift"))
if not sources:
    sys.exit("error: no sources under Sources/ClikgateMessages")
blocks = sorted((ios / "Sources/ClikgateEngageBlocks").rglob("*.swift"))
if not blocks:
    sys.exit("error: no sources under Sources/ClikgateEngageBlocks")
sources += blocks

ALLOWED_IMPORTS = {
    "Foundation", "UIKit", "AppKit", "SwiftUI", "Combine", "CoreGraphics", "CoreText", "ImageIO", "QuartzCore", "CryptoKit",
    "Network", "Dispatch", "os", "os.log", "SafariServices", "Clikgate", "ClikgateEngage",
}
RULES = [
    ("a forced unwrap (use `guard let` and throw a reason)", re.compile(r"[A-Za-z0-9_\)\]\}>]!(?![=A-Za-z0-9_])")),
    ("try!", re.compile(r"\btry!")),
    ("as!", re.compile(r"\bas!")),
    ("an implicitly unwrapped type", re.compile(r":\s*[A-Z][A-Za-z0-9_<>\[\],.?]*!(?!=)\s*(=|$|\{|,|\))")),
    ("fatalError / precondition / assert (throw a reason instead)", re.compile(r"\b(fatalError|preconditionFailure|precondition|assertionFailure|assert)\s*\(")),
    ("unowned (use weak)", re.compile(r"\bunowned\b")),
    # A dispatch queue's `sync` takes a closure (`queue.sync { }`, `sync(execute:)`, `sync(flags:)`); a method of the
    # module's own that is called `sync` and takes values (`loader.sync(needs, network: …)`) isn't one
    ("the main thread waiting for other work",
     re.compile(r"\.sync\s*\{|\.sync\s*\(\s*(?:execute|flags)\s*:|\.sync\s*\(\s*\)|DispatchSemaphore|DispatchGroup\(\)|\.wait\(\)|\.waitUntil")),
    ("a web view or a script engine", re.compile(r"\b(WKWebView|UIWebView|WebKit|JavaScriptCore|JSContext|SFSafariViewController\(coder)\b")),
    ("an API that needs a permission", re.compile(
        r"\b(AVCaptureDevice|PHPhotoLibrary|CLLocationManager|requestAuthorization|ATTrackingManager|CNContactStore|EKEventStore|CBCentralManager)\b")),
    ("an API the privacy manifest doesn't declare", re.compile(
        r"\b(UserDefaults|creationDate|modificationDate|contentModificationDate|creationDateKey|contentModificationDateKey|systemUptime|mach_absolute_time|activeInputModes)\b")),
    ("printing", re.compile(r"(^|[^\w.])(print|debugPrint|dump|NSLog)\s*\(")),
    ("what names the person (a message call carries the SDK key, the SDK's version and the installation id only)",
     re.compile(r"\b(identityToken|customerUserId)\b|\bcontext\.headers\b|\$0\.headers\b")),
]
# The same in a string: the header that carries the identity token
IDENTITY_HEADER = re.compile(r"Identity-Token", re.IGNORECASE)
SLEEP = re.compile(r"\bThread\.sleep\b|\busleep\(|\bsleep\(")

def code_of(line: str) -> str:
    """The line without string literals and without a trailing comment."""
    out, i, quoted = [], 0, False
    while i < len(line):
        c = line[i]
        if quoted:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                quoted = False
            i += 1
            continue
        if c == '"':
            quoted = True
            out.append('""')
            i += 1
            continue
        if line.startswith("//", i):
            break
        out.append(c)
        i += 1
    return "".join(out)

# The rules check themselves first: what must be caught is, and what is allowed passes
WAITING = dict(RULES)["the main thread waiting for other work"]
for sample, caught in [
    ("queue.sync { work() }", True), ("DispatchQueue.main.sync(execute: item)", True), ("lock.sync(flags: .barrier) { }", True),
    ("DispatchQueue.global().sync{ }", True), ("semaphore.wait()", True), ("let group = DispatchGroup()", True),
    ("loader.sync(needs, network: network) { stored($0) }", False), ("assetLoader.sync([need], network: .wifi, stored: done)", False),
    ("queue.async { work() }", False), ("func sync(_ needs: [MsgAssetNeed]) {", False),
]:
    if bool(WAITING.search(code_of(sample))) != caught:
        sys.exit(f"error: the safety rule about waiting {'misses' if caught else 'wrongly flags'}: {sample}")
PERSON = RULES[-1][1]
for sample, caught in [
    ("for (name, value) in context.headers { request.setValue(value, forHTTPHeaderField: name) }", True),
    ("let token = context.identityToken", True), ("completion(context.map { $0.headers })", True), ("body[id] = context.customerUserId", True),
    ("request.setValue(context.sdkKey, forHTTPHeaderField: name)", False), ("accept(response.body, header: response.headers[name])", False),
    ("func send(_ path: String, headers: [String: String])", False), ("for (name, value) in headers { }", False),
]:
    if bool(PERSON.search(code_of(sample))) != caught:
        sys.exit(f"error: the safety rule about what names the person {'misses' if caught else 'wrongly flags'}: {sample}")

problems = []
for path in sources:
    rel = path.relative_to(ios)
    in_block_comment = False
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        line = raw
        if in_block_comment:
            if "*/" in line:
                in_block_comment = False
            continue
        if line.strip().startswith("/*"):
            in_block_comment = "*/" not in line
            continue
        code = code_of(line)
        if not code.strip():
            continue
        if IDENTITY_HEADER.search(line.split("//")[0]):
            problems.append(f"{rel}:{number}: the identity token's header (a message call never carries it): {raw.strip()[:110]}")
        imported = re.match(r"^\s*(?:@[_A-Za-z()]+\s+)*import\s+(?:(?:struct|class|enum|protocol|func|var|let|typealias)\s+)?([A-Za-z0-9_.]+)", code)
        own = {"ClikgateMessages", "ObjectiveC"} if path in blocks else set()
        if imported and imported.group(1) not in ALLOWED_IMPORTS | own:
            problems.append(f"{rel}:{number}: imports {imported.group(1)} (only system frameworks and the core SDK)")
        for label, pattern in RULES:
            if pattern.search(code):
                problems.append(f"{rel}:{number}: {label}: {raw.strip()[:110]}")
        if SLEEP.search(code) and rel.name != "Guard.swift":
            problems.append(f"{rel}:{number}: sleeping (only the fault-injection code may): {raw.strip()[:110]}")

# The core SDK and Engage never mention the message module (nor the message module its blocks)
for path in sorted((ios / "Sources/ClikgateMessages").rglob("*.swift")):
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        if "ClikgateEngageBlocks" in raw.split("//")[0]:
            problems.append(f"{path.relative_to(ios)}:{number}: the message module refers to its blocks add-on: {raw.strip()[:110]}")
for folder in ("Sources/Clikgate", "Sources/ClikgateEngage"):
    for path in sorted((ios / folder).rglob("*.swift")):
        for number, raw in enumerate(path.read_text().splitlines(), 1):
            if "ClikgateMessages" in raw or re.search(r"\bMsg[A-Z]\w+", raw):
                problems.append(f"{path.relative_to(ios)}:{number}: the core SDK refers to the message module: {raw.strip()[:110]}")

for problem in problems:
    print(problem)
if problems:
    sys.exit(f"\nerror: {len(problems)} safety problem(s) in the in-app message module")
print(f"in-app message safety rules: {len(sources)} files ({len(blocks)} of the Question and Reveal blocks), nothing found")
PY
