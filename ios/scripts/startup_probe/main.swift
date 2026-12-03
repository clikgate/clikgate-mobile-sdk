import Foundation

// Measures what the in-app message module costs an app's start, in a release build (ios/scripts/check_startup.sh
// compiles this file together with the module's platform-neutral sources and runs it).
//
// "At the start" the app's main thread does three things with the module: it comes into being (the services, the
// gate, the queue), the developer's switch may be set, and the first questions are asked (may it draw? is there
// anything to prepare?). Everything else (reading the crash note, reading the image store, laying out, decoding)
// happens on the background queue and isn't the main thread's time.
//
// Prints one line per case and exits with 1 when a case takes longer than the limit.

struct ProbeHost: MsgCoreHost {
    let activated: Bool
    func isFeatureEnabled(_ key: String) -> Bool { activated && key == MsgGate.featureKey }
}

func milliseconds(_ work: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    work()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clikgate-startup-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: folder) }
var failed = false

func report(_ name: String, _ took: Double) {
    let limit = MsgLimits.startupMilliseconds
    let line = String(format: "%@: %.3f ms on the main thread (limit %.0f ms)", name, took, limit)
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
    if took >= limit { failed = true }
}

// The organisation's public signing keys, as an app gives them at its start (these four are the public test keys
// of the shared signing vectors: three Ed25519 keys and a P-256 one). Reading them is main-thread time.
let signingKeys = [
    "cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq",
    "cgpk_backup_ah74gknfzbl3nongrulyig7547dvylwplkxdml4kpbkpgxd7anma7tw2r5tq",
    "cgpk_test_ag4czli6otrd5tltm7zqpxywtjee5uani27a4o3brriw3yrb3pvuosewmnvq",
    "cgpk_live_alg6ayxx2imka7n6y6lz3tmd6o2g2v3kj2rcruus22lk7k26osmrmjxwzbel5hmadhxsohgpx46jrncdumfh35nxkdwls5irlwm32tv7zvmz4ei",
]

// 1. No message was ever published: the module comes into being and answers "no" (the very first use, cold)
var dormant: MsgServices?
report("not activated", milliseconds {
    let services = MsgServices(host: ProbeHost(activated: false), assetDirectory: folder.appendingPathComponent("a"),
                               stateDirectory: folder.appendingPathComponent("s"), enabledInInfoPlist: true)
    services.signing.setKeys(signingKeys)
    services.gate.setEnabledInApp(true)
    services.startIfActive()
    _ = services.gate.mayDraw
    dormant = services
})
if FileManager.default.fileExists(atPath: folder.path) {
    FileHandle.standardOutput.write(Data("error: a dormant module touched the disk\n".utf8))
    failed = true
}

// 2. Messages are live: the module starts and hands its first message to the background queue
let layout = try MsgLayoutParser.parse([
    "schema_version": 1, "design_mode": "custom",
    "root": ["id": "root", "type": "container", "style": ["padding": 16], "children": [
        ["id": "h", "type": "heading", "text": "t_title"], ["id": "b", "type": "text", "text": "t_body"],
        ["id": "go", "type": "button", "text": "t_go", "action": ["type": "close"]],
    ]],
], format: "inline_card")
var env = MsgLayoutEnvironment(width: 358)
env.texts = ["t_title": "Fund your wallet", "t_body": "Add money today and send it to anyone, with no fees this month.", "t_go": "Fund now"]
let request = MsgPrepareRequest(message: MsgRef(id: "probe"), layout: layout, env: env)
let prepared = DispatchSemaphore(value: 0)
var active: MsgServices?
report("activated, first message handed to the background", milliseconds {
    let services = MsgServices(host: ProbeHost(activated: true), assetDirectory: folder.appendingPathComponent("a2"),
                               stateDirectory: folder.appendingPathComponent("s2"), enabledInInfoPlist: true)
    services.signing.setKeys(signingKeys)
    services.gate.setRemote(.active)
    services.startIfActive()
    let preparer = services.preparer
    services.queue.async {
        _ = try? preparer.prepare(request, deadline: MsgDeadline(milliseconds: MsgLimits.prepareMilliseconds))
        prepared.signal()
    }
    _ = services.gate.mayDraw
    active = services
})
prepared.wait()

if active?.signing.keyIds.count != signingKeys.count || active?.gate.mayDraw != true {
    FileHandle.standardOutput.write(Data("error: the module didn't start with its signing keys\n".utf8))
    failed = true
}

// 3. The questions every later screen asks, a thousand times
if let services = active {
    report("1,000 gate questions", milliseconds {
        for _ in 0..<1_000 { _ = services.gate.mayDraw }
    })
}
_ = dormant
exit(failed ? 1 : 0)
