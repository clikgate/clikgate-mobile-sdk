import CoreText
import SwiftUI
import UIKit
@testable import ClikgateMessages

/// Draws one preview job with the SDK's own renderer and writes its result.
///
/// A job folder holds `job.json` and `files/` (the font files and images); the renderer writes `out/result.json`
/// and `out/frame-N.png`, or `out/error.json` when it couldn't draw. The message goes through exactly what an app
/// runs: the layout parser, the theme's styles, the image store and its checks, the preparer (layout and image
/// decoding off the main thread), the block components, and a place (inline formats) or the overlay host (bottom
/// sheet, dialog, full-screen). The `swiftui` variant hosts the place in SwiftUI, as `ClikgatePlace` does; the
/// `uikit` variant puts it straight in a UIKit view.
@MainActor
final class PreviewRenderer {
    struct Failure: Error {
        var reason: String
        var detail: String
        var retryable = false
    }

    private struct AlwaysOn: MsgCoreHost {
        func isFeatureEnabled(_ key: String) -> Bool { true }
    }

    let version: String
    init(version: String) { self.version = version }

    // MARK: A batch

    /// Draws every job folder in `batch`. Each job ends with a result or an error file.
    func render(batch: URL) {
        let folders = ((try? FileManager.default.contentsOfDirectory(at: batch, includingPropertiesForKeys: nil)) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("job.json").path) }.sorted { $0.path < $1.path }
        for folder in folders {
            autoreleasepool { render(job: folder) }
        }
    }

    func render(job folder: URL) {
        let out = folder.appendingPathComponent("out")
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            var result = try draw(folder, out: out)
            result["timings_ms"] = ["total": Int((DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)]
            try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]).write(to: out.appendingPathComponent("result.json"))
        } catch let failure as Failure {
            write(error: failure, to: out)
        } catch {
            write(error: Failure(reason: "harness_error", detail: String(describing: error).prefix(300).description, retryable: true), to: out)
        }
    }

    private func write(error: Failure, to out: URL) {
        let body: [String: Any] = ["reason": error.reason, "detail": error.detail, "retryable": error.retryable]
        try? JSONSerialization.data(withJSONObject: body).write(to: out.appendingPathComponent("error.json"))
    }

    // MARK: One job

    private func draw(_ folder: URL, out: URL) throws -> [String: Any] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("job.json")),
              let job = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(reason: "bad_job", detail: "job.json can't be read")
        }
        guard let jobId = job["job_id"] as? String, jobId.hasPrefix("ipj_"), jobId.count == 30,
              let caseInfo = job["case"] as? [String: Any], let variant = caseInfo["variant"] as? String,
              let device = job["device"] as? [String: Any], let format = job["format"] as? String,
              let available = (job["available_width"] as? NSNumber)?.doubleValue else {
            throw Failure(reason: "bad_job", detail: "a required field is missing")
        }
        guard ["swiftui", "uikit"].contains(variant) else { throw Failure(reason: "unknown_variant", detail: variant) }
        let files = folder.appendingPathComponent("files")
        let renderer: [String: Any] = ["platform": "ios", "variant": variant, "version": version]
        var warnings: [String] = []

        // Fonts: each weight's file, registered for this job only
        let font = job["font"] as? [String: Any] ?? [:]
        let source = font["source"] as? String ?? "system"
        var registered: [URL] = []
        var weights: [Int] = []
        for file in font["files"] as? [[String: Any]] ?? [] {
            guard let name = file["name"] as? String, !name.contains("/") else { continue }
            let url = files.appendingPathComponent(name)
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) { registered.append(url) }
            if let weight = (file["weight"] as? NSNumber)?.intValue { weights.append(weight) }
            if file["variation"] is [String: Any] { warnings.append("variable_font_default_instance") }
        }
        defer { for url in registered { CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil) } }
        let family = source == "system" ? nil : font["family"] as? String

        // The module, as an app has it, with a store of its own for this job's images
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("clikgate-preview-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let services = MsgServices(host: AlwaysOn(), assetDirectory: scratch.appendingPathComponent("assets"),
                                   stateDirectory: scratch.appendingPathComponent("state"), enabledInInfoPlist: true)
        services.gate.setRemote(.active)
        services.sentinel.load()
        var theme = Self.theme(job["theme"] as? [String: Any] ?? [:])
        theme.fontFamily = family
        theme.weights = Array(Set(weights)).sorted()
        services.setStyles(MsgThemeStyles(theme: theme))
        let runtime = MsgRuntime(services: services)
        defer {
            runtime.hideAll()
            runtime.ambient.invalidate()
        }
        MsgBlocks.register(in: runtime.components) { _ in }

        var assets: [String: MsgAssetRef] = [:]
        let density = (device["density"] as? NSNumber)?.doubleValue ?? 2
        for (assetId, raw) in job["images"] as? [String: Any] ?? [:] {
            guard let image = raw as? [String: Any], let name = image["name"] as? String, !name.contains("/"),
                  let sha = image["sha256"] as? String, let bytes = try? Data(contentsOf: files.appendingPathComponent(name)),
                  let ref = MsgAssetRef(sha256: sha, bytes: bytes.count), services.store.store(bytes, as: ref) != .mismatch else {
                throw Failure(reason: "image_unreadable", detail: assetId)
            }
            assets[assetId] = ref
        }

        // The layout, read as the phone reads it: content it can't draw is a skip, as on a phone
        let layout: MsgLayout
        do {
            layout = try MsgLayoutParser.parse(job["layout"], format: format)
        } catch {
            return ["protocol": 2, "job_id": jobId, "status": "skipped", "renderer": renderer, "frames": [],
                    "skip_reason": MsgSkipReason.from(error).rawValue, "warnings": warnings]
        }
        var env = MsgLayoutEnvironment(width: Double(runtime.layoutWidth(for: layout, placeWidth: CGFloat(available))))
        env.textScale = (caseInfo["text_scale"] as? NSNumber)?.doubleValue ?? 1
        env.isRTL = caseInfo["direction"] as? String == "rtl"
        env.isDark = caseInfo["appearance"] as? String == "dark"
        env.now = (job["clock"] as? String).flatMap(MsgJSON.date) ?? Date()
        env.goalsDone = Set(job["progress_done"] as? [String] ?? [])
        env.fontFamily = family
        let values = job["values"] as? [String: String] ?? [:]
        for (id, text) in job["texts"] as? [String: String] ?? [:] { env.texts[id] = MsgLanguages.fill(text, values: values, fallbacks: [:]) }
        let request = MsgPrepareRequest(message: MsgRef(id: jobId), layout: layout, env: env, assets: assets, screenScale: density)
        let reports = Reports()
        services.guardian.setReporter(reports)
        guard let prepared = wait(for: request, runtime: runtime) else {
            return ["protocol": 2, "job_id": jobId, "status": "skipped", "renderer": renderer, "frames": [],
                    "skip_reason": (reports.first ?? .internalError).rawValue, "warnings": warnings]
        }

        let stage = Stage(device: device, dark: env.isDark, overlay: !layout.format.isInline, swiftUI: variant == "swiftui")
        defer { stage.tearDown() }
        var frames: [[String: Any]] = []
        if layout.format.isInline {
            let count = layout.format == .inlineCarousel ? prepared.surfaces.count : 1
            let place = try stage.place(prepared, runtime: runtime, width: available, theme: theme)
            for index in 0..<count {
                stage.settle()
                if let carousel = place.content as? MsgCarouselView {
                    carousel.go(to: index, animated: false)
                    stage.settle()
                }
                let png = "frame-\(index).png"
                try stage.capture().write(to: out.appendingPathComponent(png))
                frames.append(["index": index, "slide_id": prepared.surfaces[index].slideId ?? NSNull(), "png": png,
                               "root_id": prepared.surfaces[index].rootId,
                               "boxes": Self.boxes(place: place, prepared: prepared, index: index, window: stage.window)])
            }
        } else {
            // Pop-up messages take their scene's size: the simulator must be the job's phone
            let screen = stage.window.windowScene?.coordinateSpace.bounds.size ?? .zero
            guard abs(screen.width - stage.size.width) < 0.5, abs(screen.height - stage.size.height) < 0.5 else {
                throw Failure(reason: "device_mismatch", detail: "the simulator's screen is \(Int(screen.width))x\(Int(screen.height)), not the job's phone")
            }
            guard let host = runtime.overlayHost(near: stage.root.view),
                  runtime.present(prepared, near: stage.root.view, backdrop: nil, relayout: nil, onDismiss: { _ in }) else {
                return ["protocol": 2, "job_id": jobId, "status": "skipped", "renderer": renderer, "frames": [],
                        "skip_reason": (reports.first ?? .hostUnavailable).rawValue, "warnings": warnings]
            }
            stage.settle(0.7)
            try stage.capture(extra: host.window).write(to: out.appendingPathComponent("frame-0.png"))
            let reported = host.reportedBoxes()
            let blocks = Self.json(reported.filter { $0.type != "chrome" }, surface: prepared.surfaces[0])
                + reported.filter { $0.type == "chrome" }.map { $0.json }
            frames.append(["index": 0, "slide_id": NSNull(), "png": "frame-0.png", "root_id": prepared.surfaces[0].rootId, "boxes": blocks])
        }
        if family != nil, services.fonts.missedFamily { warnings.append("font_family_not_found") }
        return ["protocol": 2, "job_id": jobId, "status": "rendered", "renderer": renderer, "frames": frames, "warnings": warnings]
    }

    /// The theme as the preview service sends it: `colors`, `dark_colors`, `corner_radius`.
    static func theme(_ raw: [String: Any]) -> MsgTheme {
        var theme = MsgTheme()
        for (token, value) in raw["colors"] as? [String: String] ?? [:] {
            if let color = MsgColor(hex: value.count == 7 || value.count == 9 ? value : "") { theme.set(token, light: color, dark: nil) }
        }
        for (token, value) in raw["dark_colors"] as? [String: String] ?? [:] {
            if let color = MsgColor(hex: value), MsgLayout.colorTokens.contains(token) { theme.dark[token] = color }
        }
        if let radius = (raw["corner_radius"] as? NSNumber)?.doubleValue { theme.cornerRadius = radius }
        return theme
    }

    private final class Reports: MsgSkipReporting, @unchecked Sendable {
        private let lock = NSLock()
        private var reasons: [MsgSkipReason] = []
        func messageSkipped(_ reason: MsgSkipReason, message: MsgRef?, site: MsgSite) {
            lock.lock(); reasons.append(reason); lock.unlock()
        }
        var first: MsgSkipReason? {
            lock.lock(); defer { lock.unlock() }
            return reasons.first
        }
    }

    private func wait(for request: MsgPrepareRequest, runtime: MsgRuntime) -> MsgPrepared? {
        let result = Box<MsgPrepared?>()
        var done = false
        runtime.prepare(request) { prepared in
            result.value = prepared
            done = true
        }
        let end = Date().addingTimeInterval(20)
        while !done, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        return result.value ?? nil
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    // MARK: Boxes

    /// The blocks of the inline message on screen, in the screenshot's coordinates, plus the carousel's chrome.
    private static func boxes(place: MsgPlaceView, prepared: MsgPrepared, index: Int, window: UIWindow) -> [[String: Any]] {
        var out: [[String: Any]] = []
        if let surface = place.content as? MsgSurfaceView {
            out = json(surface.reportedBoxes(in: window), surface: surface.surface)
        } else if let carousel = place.content as? MsgCarouselView {
            let slides = carousel.scroll.subviews.compactMap { $0 as? MsgSurfaceView }
            if let current = slides.first(where: { $0.surface.slideId == prepared.surfaces[index].slideId }) {
                out = json(current.reportedBoxes(in: window), surface: current.surface)
                let mine = current.convert(current.bounds, to: window)
                let edge = carousel.convert(carousel.bounds, to: window)
                // The next slide's visible edge in a "peek" carousel
                if let next = slides.first(where: { $0 !== current && $0.convert($0.bounds, to: window).minX >= mine.maxX - 0.5 }) {
                    let visible = next.convert(next.bounds, to: window).intersection(edge)
                    if !visible.isNull, visible.width > 0.5 {
                        out.append(MsgReportedBox(chrome: "$peek", x: Double(visible.minX), y: Double(visible.minY),
                                                  w: Double(min(visible.width, 41)), h: Double(visible.height)).json)
                    }
                }
            }
            if let indicator = carousel.subviews.compactMap({ $0 as? MsgCarouselIndicator }).first {
                let marks = indicator.convert(indicator.marksFrame, to: window)
                out.append(MsgReportedBox(chrome: "$indicator", x: Double(marks.minX), y: Double(marks.minY), w: Double(marks.width),
                                          h: Double(marks.height)).json)
            }
        }
        return out
    }

    /// Each block's report with what protocol 2 adds: its own opacity (not its containers'), gradient and shadow.
    static func json(_ reported: [MsgReportedBox], surface: MsgSurfaceLayout) -> [[String: Any]] {
        let byId = Dictionary(surface.boxes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return reported.map { report in
            var out = report.json
            guard let box = byId[report.id] else { return out }
            out["opacity"] = box.style.opacity
            if case .gradient(let gradient)? = box.style.background {
                out["gradient"] = ["type": "linear", "angle": gradient.angle,
                                   "stops": gradient.stops.map { ["color": $0.color.hex, "offset": $0.at] }]
            }
            if let shadow = box.style.shadow, let color = shadow.color {
                let scale = surface.scale
                out["shadow"] = ["color": color.hex, "x": shadow.x * scale, "y": shadow.y * scale, "blur": shadow.blur * scale, "spread": 0]
            }
            return out
        }
    }
}

/// The phone's screen for one job: a window of the device's size in points, a plain background behind pop-up
/// messages and a transparent one behind inline ones.
@MainActor
final class Stage {
    let window: UIWindow
    let root: UIViewController
    let size: CGSize
    private let density: CGFloat
    private let safeTop: CGFloat
    private let swiftUI: Bool

    init(device: [String: Any], dark: Bool, overlay: Bool, swiftUI: Bool) {
        size = CGSize(width: (device["width"] as? NSNumber)?.doubleValue ?? 375, height: (device["height"] as? NSNumber)?.doubleValue ?? 667)
        density = CGFloat((device["density"] as? NSNumber)?.doubleValue ?? 2)
        safeTop = CGFloat((device["safe_top"] as? NSNumber)?.doubleValue ?? 20)
        self.swiftUI = swiftUI
        let background = overlay ? (dark ? UIColor(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x12 / 255.0, alpha: 1)
                                         : UIColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF2 / 255.0, alpha: 1)) : .clear
        root = swiftUI ? UIHostingController(rootView: Color(background).ignoresSafeArea()) as UIViewController : UIViewController()
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.backgroundColor = .clear
        window.rootViewController = root
        root.view.backgroundColor = background
        window.isHidden = false
        root.view.frame = window.bounds
    }

    /// Shows an inline message in a place `width` wide, the way the variant's apps host places.
    func place(_ prepared: MsgPrepared, runtime: MsgRuntime, width: Double, theme: MsgTheme) throws -> MsgPlaceView {
        let w = CGFloat(width)
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 0, width: w, height: 0))
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let shown = runtime.show(prepared, in: place, animated: false) { carousel in
            guard let settings = prepared.layout.carousel, settings.indicator != .none, carousel.pageCount > 1 else { return }
            let indicator = MsgCarouselIndicator(style: settings.indicator, carousel: carousel,
                                                 active: theme.color("primary", isDark: prepared.env.isDark),
                                                 inactive: theme.color("muted", isDark: prepared.env.isDark).withAlpha(110))
            carousel.setFooter(indicator, height: MsgCarouselIndicator.height)
            carousel.onPageChange = { [weak indicator] page in indicator?.update(page: page) }
        }
        guard shown else { throw PreviewRenderer.Failure(reason: "render_failed", detail: "the place couldn't show the message") }
        let origin = CGPoint(x: (size.width - w) / 2, y: safeTop + 16)
        if swiftUI {
            // As `ClikgatePlace` hosts it: a representable with the place's height as its frame
            let host = UIHostingController(rootView: HostedPlace(place: place).frame(width: w, height: place.currentHeight).ignoresSafeArea())
            host.view.backgroundColor = .clear
            host.view.frame = CGRect(origin: origin, size: CGSize(width: w, height: place.currentHeight))
            root.addChild(host)
            root.view.addSubview(host.view)
            host.didMove(toParent: root)
        } else {
            place.frame.origin = origin
            root.view.addSubview(place)
        }
        root.view.layoutIfNeeded()
        return place
    }

    func settle(_ seconds: Double = 0.15) {
        window.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        window.layoutIfNeeded()
    }

    /// The screen as the phone draws it: 8-bit sRGB at the device's density, the app's window and the overlay window.
    func capture(extra: UIWindow? = nil) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = density
        format.preferredRange = .standard
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for target in [window, extra].compactMap({ $0 }) {
                // A window that isn't on a display (Mac Catalyst runs) can't be snapshotted: draw its layers instead
                if !target.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true) {
                    target.layer.render(in: context.cgContext)
                }
            }
        }
        guard let png = image.pngData() else { throw PreviewRenderer.Failure(reason: "capture_failed", detail: "no PNG", retryable: true) }
        return png
    }

    func tearDown() {
        window.isHidden = true
        window.rootViewController = nil
    }
}

/// The place in SwiftUI: a representable hosting the SDK's place view, sized by the place's own height.
struct HostedPlace: UIViewRepresentable {
    let place: MsgPlaceView
    func makeUIView(context: Context) -> MsgPlaceView { place }
    func updateUIView(_ uiView: MsgPlaceView, context: Context) {}
}
