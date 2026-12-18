import Foundation

/// The parts of the message module that don't draw: the gate, the guard, the work queue, the image store and
/// decoder, the fonts and the layout engine. All of it is safe to use from any thread, and creating it costs
/// almost nothing: no file is opened and no network call is made until the gate is open and there is work to do.
final class MsgServices: @unchecked Sendable {
    let breaker = MsgBreaker()
    let guardian: MsgGuard
    let queue: MsgWorkQueue
    let sentinel: MsgCrashSentinel
    /// The organisation's public keys built into the app, and the check of every message's signature.
    let signing = MsgSigning()
    let gate: MsgGate
    let store: MsgAssetStore
    let budget = MsgImageBudget()
    let decoder: MsgImageDecoder
    let fonts = MsgFontBook()
    let measurer: MsgTextMeasuring
    /// The app's own values for a message's words: asked for just before a message is drawn, never kept.
    let locals = MsgLocalValues()

    private let lock = NSLock()
    private var styles: MsgStyleResolving = MsgDesignFrameStyles()
    private var started = false

    /// `stateDirectory`: where the crash note lives (Application Support, so clearing the cache doesn't lose it).
    /// `clock`: what the guard's main-thread limit and the work queue's limits count on (tests give their own).
    init(host: MsgCoreHost, assetDirectory: URL = MsgAssetStore.defaultDirectory(), stateDirectory: URL = MsgServices.defaultStateDirectory(),
         enabledInInfoPlist: Bool = MsgGate.enabledInInfoPlist(), clock: MsgClock = MsgSystemClock()) {
        guardian = MsgGuard(breaker: breaker, clock: clock)
        queue = MsgWorkQueue(guardian: guardian, clock: clock)
        sentinel = MsgCrashSentinel(directory: stateDirectory)
        gate = MsgGate(host: host, breaker: breaker, sentinel: sentinel, signing: signing, enabledInInfoPlist: enabledInInfoPlist)
        store = MsgAssetStore(directory: assetDirectory, freeBytes: { MsgAssetStore.volumeFreeBytes(assetDirectory) })
        decoder = MsgImageDecoder(budget: budget)
        measurer = MsgCoreTextMeasurer(fonts: fonts)
    }

    static func defaultStateDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clikgate", isDirectory: true).appendingPathComponent("messages", isDirectory: true)
    }

    /// **Extension point.** The theme code sets the resolver that knows the app's theme (Match my app); until
    /// then only the design-frame defaults apply.
    func setStyles(_ resolver: MsgStyleResolving) {
        lock.lock()
        styles = resolver
        lock.unlock()
    }

    var styleResolver: MsgStyleResolving {
        lock.lock(); defer { lock.unlock() }
        return styles
    }

    var engine: MsgLayoutEngine { MsgLayoutEngine(measurer: measurer, styles: styleResolver) }

    var preparer: MsgPreparer { MsgPreparer(engine: engine, store: store, decoder: decoder, sentinel: sentinel) }

    /// The first time the module has work to do (the gate is open): reads the crash note, off the main thread.
    /// Does nothing while the gate is closed, and nothing the second time.
    func startIfActive() {
        guard gate.mayUseNetwork else { return }
        lock.lock()
        let first = !started
        started = true
        lock.unlock()
        guard first else { return }
        queue.async { [sentinel, gate, guardian] in
            if sentinel.load(), sentinel.isBlocked {
                guardian.failed(.previousCrash, message: nil, site: .surfaceBuild)
            }
            gate.refresh()
        }
    }
}
