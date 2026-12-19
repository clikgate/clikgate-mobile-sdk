import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Everything a drawing test needs: services with a private folder, a runtime of its own, and a window.
@MainActor
final class Stage {
    let folder: URL
    let host = FakeHost(activated: true)
    let services: MsgServices
    let ambient = MsgAmbient()
    let runtime: MsgRuntime
    let reports = SkipCollector()
    let window: UIWindow
    let root = UIViewController()
    let image = TestIds.make("ias_", "W")
    let message = MsgRef(id: TestIds.make("iam_", "S"), version: 1)
    private(set) var imageRef: MsgAssetRef?

    init(_ test: XCTestCase, size: CGSize = CGSize(width: 390, height: 844)) {
        Stage.prepareProcess()
        MsgFault.disarmAll()
        folder = TestFiles.folder(test)
        services = MsgServices(host: host, assetDirectory: folder.appendingPathComponent("assets"), stateDirectory: folder.appendingPathComponent("state"),
                               clock: ThreadRunningClock())
            .withKeys()
        services.gate.setRemote(.active)
        services.guardian.setReporter(reports)
        services.sentinel.load()
        runtime = MsgRuntime(services: services, ambient: ambient)
        // Whatever state the test process itself is in, the app under test is in front and active
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = root
        window.isHidden = false
        root.view.frame = window.bounds
        root.view.backgroundColor = .white
        let ambient = self.ambient
        let window = self.window
        let runtime = self.runtime
        test.addTeardownBlock { @MainActor in
            MsgFault.disarmAll()
            runtime.hideAll()   // an overlay a test left open would still be in the scene for the next test
            ambient.invalidate()
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    var scene: UIWindowScene? { window.windowScene }

    /// Keeps the test process's one scene alive between tests (a scene that loses its last window goes away).
    private static var anchor: UIWindow?

    /// Under Mac Catalyst the tests run in a bare process, not a started app. Scroll views ask AppKit's
    /// application object for the scroller style, so it has to exist before the first one is made.
    static func prepareProcess() {
        guard anchor == nil else { return }
        #if targetEnvironment(macCatalyst)
        if let application = NSClassFromString("NSApplication") as? NSObject.Type {
            _ = application.perform(NSSelectorFromString("sharedApplication"))
        }
        #endif
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        window.isHidden = false
        anchor = window
    }

    /// Stores a picture as a downloaded image.
    @discardableResult
    func storeImage(width: Int = 1_080, height: Int = 540) -> MsgAssetRef {
        let data = TestImages.data(width: width, height: height)
        let ref = MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: data.count)!
        XCTAssertEqual(services.store.store(data, as: ref), .stored)
        imageRef = ref
        return ref
    }

    // MARK: Layouts

    func block(_ id: String, _ type: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["id": id, "type": type]
        for (key, value) in extra { out[key] = value }
        return out
    }

    /// A card with a picture, a heading, some text, a badge and two buttons.
    func cardContent(mode: String = "custom", picture: Bool = true, suffix: String = "") -> [String: Any] {
        var children: [[String: Any]] = [
            block("h" + suffix, "heading", ["text": "t_title", "style": mode == "match_app" ? [:] : ["color": "#FFFFFF"]]),
            block("body" + suffix, "text", ["text": "t_body"]),
            block("row" + suffix, "container", ["direction": "horizontal", "children": [
                block("go" + suffix, "button", ["text": "t_go", "action": ["type": "deep_link", "path": "/wallet/fund"]]),
                block("no" + suffix, "button", ["text": "t_no", "variant": "secondary", "action": ["type": "close"]]),
            ]]),
        ]
        if picture { children.insert(block("pic" + suffix, "image", ["asset_id": image, "alt": "t_alt"]), at: 0) }
        let style: [String: Any] = mode == "match_app" ? [:] : ["background": "#0F3D3E", "padding": 18, "spacing": 10, "corner_radius": 14]
        return ["schema_version": 1, "design_mode": mode, "root": block("root" + suffix, "container", ["children": children, "style": style])]
    }

    func carouselContent(slides: Int = 4, settings: [String: Any] = [:]) -> [String: Any] {
        let all: [[String: Any]] = (0..<slides).map { index in
            ["id": "s\(index)", "design_mode": "custom",
             "root": block("r\(index)", "container", ["style": ["padding": 12, "background": "#FFFFFF"], "children": [
                block("p\(index)", "image", ["asset_id": image, "alt": "t_alt"]),
                block("t\(index)", "text", ["text": index % 2 == 0 ? "t_body" : "t_title"]),
             ]])]
        }
        return ["schema_version": 1, "slides": all, "carousel": settings]
    }

    var texts: [String: String] {
        ["t_title": "Fund your wallet", "t_body": "Add money today and send it to anyone, with no fees this month.", "t_go": "Fund now",
         "t_no": "Later", "t_alt": "A wallet"]
    }

    func request(_ content: [String: Any], format: String, width: CGFloat, dark: Bool = false, rtl: Bool = false) throws -> MsgPrepareRequest {
        let layout = try MsgLayoutParser.parse(content, format: format)
        var env = MsgLayoutEnvironment(width: Double(runtime.layoutWidth(for: layout, placeWidth: width)))
        env.texts = texts
        env.isDark = dark
        env.isRTL = rtl
        var assets: [String: MsgAssetRef] = [:]
        if !layout.assetIds.isEmpty { assets[image] = imageRef ?? storeImage() }
        return MsgPrepareRequest(message: message, layout: layout, env: env, assets: assets, screenScale: 2)
    }

    /// Prepares through the runtime (background queue, guard, time limit) and waits for the answer.
    func prepare(_ test: XCTestCase, _ content: [String: Any], format: String = "inline_card", width: CGFloat = 358, dark: Bool = false,
                 rtl: Bool = false) throws -> MsgPrepared? {
        let request = try request(content, format: format, width: width, dark: dark, rtl: rtl)
        let done = test.expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        runtime.prepare(request) { prepared in
            result.value = prepared
            done.fulfill()
        }
        test.wait(for: [done], timeout: 15)
        return result.value
    }

    /// Waits until the background queue has nothing left to do.
    func drain(_ test: XCTestCase) {
        let done = test.expectation(description: "drained")
        services.queue.async { done.fulfill() }
        test.wait(for: [done], timeout: 10)
    }
}

/// The time the calling thread has itself run, as the clock of the module's time limits in drawing tests. A limit
/// then counts the message work, not the time a busy test machine kept the thread waiting for a processor (a runner
/// under load made layouts "time out" that took a few milliseconds of work). Each limit is read on the thread that
/// set it: the guard times one call on the main thread, and a deadline lives in one piece of work on the work queue.
/// The tests of the limits themselves give their own clocks, and a component that must hold the main thread too long
/// keeps it busy rather than asleep.
struct ThreadRunningClock: MsgClock {
    func nowNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    /// Keeps the calling thread busy until it has run for `seconds`.
    static func busy(_ seconds: Double) {
        let clock = ThreadRunningClock(), end = clock.nowNanos() + UInt64(seconds * 1_000_000_000)
        while clock.nowNanos() < end {}
    }
}

/// Watches the main thread from a thread of its own for the module's code holding it. It asks the main thread to
/// answer, again and again, and while an answer waits it looks at the main thread every millisecond: whether it is
/// running (its own processor time), blocked waiting for something (a lock, a semaphore), and whose code is on its
/// stack. A stretch counts against the module while the module's own code (ClikgateMessages) is on the main thread's
/// stack and the thread runs it or is blocked inside it. Time the thread was only ready to run while the machine gave
/// its processors to something else (a busy test runner) never counts, and neither does the system's or the test's own
/// work on the main thread with no module code under it: on a busy runner that alone took well over 100 ms. What
/// held the main thread longest, the module's or not, is described with the code that was on its stack.
final class StallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0
    private var longestWhole = 0.0
    private var longestByClock = 0.0
    private var worst = "nothing held it"
    private var worstWhole = "nothing held it"
    private var running = true
    private let interval: Double

    /// Must be made on the main thread (it watches the thread it is made on).
    init(interval: Double = 0.005) {
        self.interval = interval
        let main = mach_thread_self()
        let pthread = pthread_self()
        let top = UInt(bitPattern: pthread_get_stackaddr_np(pthread)), size = UInt(pthread_get_stacksize_np(pthread))
        let stack = (low: top &- size, high: top)
        let thread = Thread { [weak self] in
            let frames = UnsafeMutablePointer<UInt>.allocate(capacity: StallMonitor.maxFrames)
            defer { frames.deallocate() }
            while let self = self, self.isRunning {
                let asked = DispatchTime.now().uptimeNanoseconds
                var lastRan = StallMonitor.sample(main)?.ranMilliseconds ?? 0
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                // A look's stretch (since the look before) counts as held when the thread ran in it or was blocked
                // at both ends; as the module's when the module's code is on the stack at this look
                var whole = 0.0, own = 0.0, ranAll = 0.0, waitedAll = 0.0, lastLook = asked, lastWaiting = false
                var ownStacks: [String: Double] = [:], allStacks: [String: Double] = [:]
                while answered.wait(timeout: .now() + .milliseconds(1)) == .timedOut {
                    let now = DispatchTime.now().uptimeNanoseconds
                    let state = StallMonitor.sample(main)
                    let depth = StallMonitor.stack(of: main, into: frames, within: stack)
                    // The answer may have come while this thread itself wasn't running, and the main thread gone
                    // back to sleep: then this look says nothing about the wait for it
                    if answered.wait(timeout: .now()) == .success { break }
                    let waiting = state?.waiting ?? false
                    let ran = max(0, (state?.ranMilliseconds ?? lastRan) - lastRan)
                    let waited = waiting && lastWaiting ? Double(now - lastLook) / 1_000_000 : 0
                    lastRan = state?.ranMilliseconds ?? lastRan
                    lastWaiting = waiting
                    lastLook = now
                    let held = min(Double(now - asked) / 1_000_000, ran + waited)
                    guard held > 0 else { continue }
                    ranAll += ran
                    waitedAll += waited
                    whole += held
                    let symbols = StallMonitor.symbols(frames, depth)
                    allStacks[symbols.text, default: 0] += held
                    if symbols.module {
                        own += held
                        ownStacks[symbols.text, default: 0] += held
                    }
                }
                let byClock = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1_000_000
                self.lock.lock()
                if byClock > self.longestByClock { self.longestByClock = byClock }
                if whole > self.longestWhole {
                    self.longestWhole = whole
                    self.worstWhole = String(format: "%.1f ms running, %.1f ms blocked waiting, %.1f ms by the clock; ", ranAll, waitedAll, byClock)
                        + StallMonitor.describe(allStacks)
                }
                if own > self.longest {
                    self.longest = own
                    self.worst = String(format: "%.1f ms with the module's code on the main thread, of %.1f ms held (%.1f ms by the clock); ", own, whole, byClock)
                        + StallMonitor.describe(ownStacks)
                }
                self.lock.unlock()
                Thread.sleep(forTimeInterval: self.interval)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    static let maxFrames = 128

    /// The processor time `thread` has run, in milliseconds, and whether it is blocked waiting now.
    private static func sample(_ thread: thread_act_t) -> (ranMilliseconds: Double, waiting: Bool)? {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let seconds = Double(info.user_time.seconds) + Double(info.system_time.seconds)
        let micro = Double(info.user_time.microseconds) + Double(info.system_time.microseconds)
        return (seconds * 1_000 + micro / 1_000, info.run_state == TH_STATE_WAITING)
    }

    /// The return addresses on `thread`'s stack, innermost first, by its frame pointers. The thread is held still
    /// meanwhile, and nothing here allocates while it is (it may hold the allocator's lock).
    private static func stack(of thread: thread_act_t, into frames: UnsafeMutablePointer<UInt>, within stack: (low: UInt, high: UInt)) -> Int {
        guard thread_suspend(thread) == KERN_SUCCESS else { return 0 }
        defer { thread_resume(thread) }
        var pc: UInt = 0, fp: UInt = 0, lr: UInt = 0
        #if arch(arm64)
        var state = arm_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(thread, thread_state_flavor_t(ARM_THREAD_STATE64), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        pc = UInt(state.__pc); fp = UInt(state.__fp); lr = UInt(state.__lr)
        #elseif arch(x86_64)
        var state = x86_thread_state64_t()
        var count = mach_msg_type_number_t(MemoryLayout<x86_thread_state64_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &state) {
            $0.withMemoryRebound(to: natural_t.self, capacity: Int(count)) { thread_get_state(thread, thread_state_flavor_t(x86_THREAD_STATE64), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        pc = UInt(state.__rip); fp = UInt(state.__rbp)
        #endif
        var depth = 0
        frames[depth] = pc; depth += 1
        if lr != 0 { frames[depth] = lr; depth += 1 }
        while depth < maxFrames, fp >= stack.low, fp &+ 16 <= stack.high, fp % 8 == 0,
              let next = UnsafePointer<UInt>(bitPattern: fp) {
            let caller = next[1], up = next[0]
            if caller == 0 { break }
            frames[depth] = caller; depth += 1
            guard up > fp else { break }
            fp = up
        }
        return depth
    }

    /// The names of the code at `frames` (the innermost few that aren't the module's, then the module's), and
    /// whether any of it is the module's own code.
    private static func symbols(_ frames: UnsafeMutablePointer<UInt>, _ depth: Int) -> (text: String, module: Bool) {
        var names: [String] = [], module = false, ownNames: [String] = []
        for index in 0..<depth {
            var info = Dl_info()
            // (A return address points just past its call)
            guard dladdr(UnsafeRawPointer(bitPattern: max(1, frames[index] &- 1)), &info) != 0 else { continue }
            let name = info.dli_sname.map { String(cString: $0) } ?? (info.dli_fname.map { String(cString: $0) }.map { ($0 as NSString).lastPathComponent } ?? "?")
            if name.hasPrefix("$s16ClikgateMessages") || name.hasPrefix("_$s16ClikgateMessages") {
                module = true
                if ownNames.count < 3, ownNames.last != name { ownNames.append(name) }
            } else if names.count < 4, names.last != name {
                names.append(name)
            }
        }
        return ((names + (ownNames.isEmpty ? [] : ["| module: "] + ownNames)).joined(separator: " < "), module)
    }

    /// The stacks that held the longest, longest first.
    private static func describe(_ stacks: [String: Double]) -> String {
        stacks.sorted { $0.value > $1.value }.prefix(3).map { String(format: "%.1f ms in ", $0.value) + $0.key }.joined(separator: "; ")
    }

    private var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    /// The longest the module's code held the main thread (running or blocked) while an answer waited, in ms.
    var longestMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return longest
    }

    /// What the longest hold by the module's code was made of, for a failure's message.
    var longestHold: String {
        lock.lock(); defer { lock.unlock() }
        return worst
    }

    /// The longest anything held the main thread (the module's code, the system's, the test's), in milliseconds.
    var longestWholeMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return longestWhole
    }

    /// What that was, with the code on the main thread's stack meanwhile, for the log.
    var longestWholeHold: String {
        lock.lock(); defer { lock.unlock() }
        return worstWhole
    }

    /// The longest an answer took by the clock, in milliseconds (with the time the machine was busy elsewhere).
    var longestByClockMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return longestByClock
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
    }
}

extension UIView {
    /// The view drawn into a bitmap (RGBA, 8 bits), with its width and height in pixels.
    @MainActor
    func bitmap(scale: CGFloat = 1) -> (pixels: [UInt8], width: Int, height: Int) {
        let width = max(1, Int(bounds.width * scale)), height = max(1, Int(bounds.height * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            layoutIfNeeded()
            layer.render(in: context)
        }
        return (pixels, width, height)
    }

    /// The "Preview" marks on this view or inside it: labels that say "Preview" in any of the SDK's languages.
    /// The SDK puts none on a preview.
    @MainActor
    var previewMarks: [UIView] {
        let words: Set<String> = ["Preview", "Aperçu", "Samfoti", "Nlele", "Àwòtẹ́lẹ̀"]
        let mine = (self as? UILabel).flatMap { $0.text }.map(words.contains) == true || accessibilityLabel.map(words.contains) == true
        return (mine ? [self] : []) + subviews.flatMap(\.previewMarks)
    }
}

/// The colour of one pixel of a bitmap.
func pixel(_ bitmap: (pixels: [UInt8], width: Int, height: Int), x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
    let index = (min(max(y, 0), bitmap.height - 1) * bitmap.width + min(max(x, 0), bitmap.width - 1)) * 4
    return (bitmap.pixels[index], bitmap.pixels[index + 1], bitmap.pixels[index + 2], bitmap.pixels[index + 3])
}

extension UIControl {
    /// What a touch does: calls every action registered for `event`. (A test process has no running app to
    /// dispatch control events, so `sendActions(for:)` does nothing there.)
    @MainActor
    func fire(_ event: UIControl.Event = .touchUpInside) {
        for target in allTargets {
            for name in actions(forTarget: target, forControlEvent: event) ?? [] {
                _ = (target as NSObject).perform(Selector(name))
            }
        }
    }
}
