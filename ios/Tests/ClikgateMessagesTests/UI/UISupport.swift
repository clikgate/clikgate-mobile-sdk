import UIKit
import XCTest
@testable import ClikgateMessages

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

/// Watches the main thread from another one: the longest time the main thread took to answer.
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

/// Watches the main thread from a thread of its own: it asks the main thread to answer, again and again, and keeps the
/// longest time the main thread held such an answer up. That time is what the main thread spent running (its own
/// processor time while the answer waited) and what it spent blocked waiting for something (a lock, a semaphore):
/// the two ways code holds it. Time it was ready to run but the machine gave its processors to something else (a busy
/// test runner, once for 0.7 s in the middle of one round) is not code holding it, and isn't counted; the longest
/// time by the clock is kept too, for the log.
final class StallMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var longest = 0.0
    private var longestByClock = 0.0
    private var worst = "nothing held it"
    private var running = true
    private let interval: Double

    /// Must be made on the main thread (it watches the thread it is made on).
    init(interval: Double = 0.005) {
        self.interval = interval
        let main = mach_thread_self()
        let thread = Thread { [weak self] in
            while let self = self, self.isRunning {
                let asked = DispatchTime.now().uptimeNanoseconds
                let ranBefore = StallMonitor.sample(main)?.ranMilliseconds ?? 0
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                // While no answer came: every millisecond, whether the main thread is blocked waiting. A wait counts
                // between two looks that both found it waiting (a main thread that was idle when asked is woken at
                // once, and from then on it is ready to run, not waiting)
                var waited = 0.0, lastLook = asked, lastWaiting = false
                while answered.wait(timeout: .now() + .milliseconds(1)) == .timedOut {
                    let now = DispatchTime.now().uptimeNanoseconds
                    let waiting = StallMonitor.sample(main)?.waiting ?? false
                    // The answer may have come while this thread itself wasn't running, and the main thread gone
                    // back to sleep: then this look says nothing about the wait for it
                    if answered.wait(timeout: .now()) == .success { break }
                    if waiting, lastWaiting { waited += Double(now - lastLook) / 1_000_000 }
                    lastWaiting = waiting
                    lastLook = now
                }
                let byClock = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1_000_000
                let ran = max(0, (StallMonitor.sample(main)?.ranMilliseconds ?? ranBefore) - ranBefore)
                let held = min(byClock, ran + waited)
                self.lock.lock()
                if held > self.longest {
                    self.longest = held
                    self.worst = String(format: "%.1f ms running, %.1f ms blocked waiting, %.1f ms by the clock", ran, waited, byClock)
                }
                if byClock > self.longestByClock { self.longestByClock = byClock }
                self.lock.unlock()
                Thread.sleep(forTimeInterval: self.interval)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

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

    private var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return running
    }

    /// The longest the main thread was held (running or blocked) while an answer waited, in milliseconds.
    var longestMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return longest
    }

    /// What the longest hold was made of, for a failure's message.
    var longestHold: String {
        lock.lock(); defer { lock.unlock() }
        return worst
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
