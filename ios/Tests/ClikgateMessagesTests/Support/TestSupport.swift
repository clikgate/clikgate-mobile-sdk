import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import ClikgateMessages

// Shared by the tests that run on a Mac (Logic) and the ones that need the simulator (UI). Nothing here uses UIKit.

/// Every character is half an em wide, as the preview service's reference renderer measures without a font.
struct HalfEmMeasurer: MsgTextMeasuring {
    func width(_ text: String, font: MsgFontSpec, letterSpacing: Double) -> Double {
        Double(text.unicodeScalars.count) * font.size * 0.5 + letterSpacing * Double(MsgTextBreaker.letters(text))
    }
}

/// The reference renderer's stand-in for an app theme (Match my app), so the engine can be compared with it on
/// every fixture. Custom designs and image banners use the SDK's own design-frame styles.
struct ReferenceStyles: MsgStyleResolving {
    static let light: [String: String] = [
        "primary": "#2563EB", "secondary": "#0F766E", "surface": "#FFFFFF", "text": "#111827", "accent": "#F59E0B",
        "on_primary": "#FFFFFF", "muted": "#6B7280",
    ]
    static let dark: [String: String] = [
        "primary": "#60A5FA", "secondary": "#2DD4BF", "surface": "#1F2937", "text": "#F9FAFB", "accent": "#FBBF24",
        "on_primary": "#0B1220", "muted": "#9CA3AF",
    ]
    private static let textSizes: [MsgBlockKind: [String: Double]] = [
        .heading: ["small": 17, "medium": 20, "large": 24], .text: ["small": 13, "medium": 15, "large": 17],
        .button: ["small": 13, "medium": 15, "large": 17], .badge: ["small": 11, "medium": 12, "large": 13],
    ]

    let design = MsgDesignFrameStyles()

    func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle {
        guard mode == .matchApp else { return try design.style(for: block, mode: mode, isRoot: isRoot, isDark: isDark) }
        let raw = block.style
        let size = raw.size ?? "medium", emphasis = raw.emphasis ?? "normal"
        func color(_ token: String?) -> MsgColor? {
            guard let token = token else { return nil }
            let palette = isDark ? Self.dark : Self.light
            return MsgColor(hex: palette[token] ?? palette["text"] ?? "#000000")
        }
        func token(_ value: MsgColorValue?) -> String? {
            if case .token(let name)? = value { return name }
            return nil
        }
        func fillToken(_ value: MsgFillValue?) -> String? {
            if case .color(let inner)? = value { return token(inner) }
            return nil
        }
        let style = MsgStyle()
        let corner = raw.corner ?? (isRoot || block.kind == .button ? "rounded" : "square")
        style.cornerRadius = corner == "rounded" ? 12 : 0
        style.isPill = corner == "pill"
        style.align = raw.align
        switch block.kind {
        case .container:
            style.spacing = ["small": 6.0, "medium": 8, "large": 12][size] ?? 8
            if isRoot { style.padding = MsgEdges(all: ["small": 12.0, "medium": 16, "large": 20][size] ?? 16) }
            if let fill = fillToken(raw.background) ?? (isRoot ? "surface" : nil) { style.background = color(fill).map(MsgFill.color) }
        case .heading, .text:
            style.fontSize = Self.textSizes[block.kind]?[size] ?? 15
            style.fontWeight = (emphasis == "high" ? 700 : (block.kind == .heading ? 600 : 400)) - (emphasis == "low" ? 100 : 0)
            style.lineHeight = block.kind == .heading ? 1.25 : 1.4
            style.color = color(token(raw.color) ?? (emphasis == "low" ? "muted" : "text"))
        case .badge:
            style.fontSize = Self.textSizes[.badge]?[size] ?? 12
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.padding = MsgEdges(top: 4, right: 8, bottom: 4, left: 8)
            style.isPill = true
            style.background = color(fillToken(raw.background) ?? "accent").map(MsgFill.color)
            style.color = color(token(raw.color) ?? "on_primary")
        case .button:
            style.fontSize = Self.textSizes[.button]?[size] ?? 15
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.minHeight = ["small": 36.0, "medium": 44, "large": 52][size] ?? 44
            style.padding = block.variant == "text" ? MsgEdges(all: 8) : MsgEdges(top: 8, right: 20, bottom: 8, left: 20)
            switch block.variant {
            case "secondary":
                style.borderWidth = 1; style.borderColor = color("primary"); style.color = color(token(raw.color) ?? "primary")
            case "text":
                style.color = color(token(raw.color) ?? "primary")
            default:
                style.background = color(fillToken(raw.background) ?? "primary").map(MsgFill.color)
                style.color = color(token(raw.color) ?? "on_primary")
            }
        case .icon:
            style.iconSize = MsgDesignFrameStyles.iconSizes[size] ?? 24
            style.color = color(token(raw.color) ?? "accent")
        case .divider:
            style.background = color("muted").map(MsgFill.color)
        case .countdown:
            style.fontSize = 28; style.fontWeight = 700; style.lineHeight = 1.2
            style.color = color(token(raw.color) ?? "text")
        case .progress:
            style.color = color(token(raw.color) ?? "primary")
            style.track = color("muted")
        case .image, .spacer:
            break
        }
        return style
    }
}

/// Collects "message not shown" reports.
final class SkipCollector: MsgSkipReporting, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(reason: MsgSkipReason, message: MsgRef?, site: MsgSite)] = []

    func messageSkipped(_ reason: MsgSkipReason, message: MsgRef?, site: MsgSite) {
        lock.lock()
        items.append((reason, message, site))
        lock.unlock()
    }

    var reasons: [MsgSkipReason] {
        lock.lock(); defer { lock.unlock() }
        return items.map { $0.reason }
    }

    var count: Int { reasons.count }

    func clear() {
        lock.lock()
        items.removeAll()
        lock.unlock()
    }
}

/// The core SDK as the gate sees it.
final class FakeHost: MsgCoreHost, @unchecked Sendable {
    private let lock = NSLock()
    private var features: [String: Bool]
    private var asked = 0

    init(activated: Bool = true) { features = [MsgGate.featureKey: activated] }

    func set(_ key: String, _ on: Bool) {
        lock.lock()
        features[key] = on
        lock.unlock()
    }

    func isFeatureEnabled(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        asked += 1
        return features[key] ?? false
    }

    var timesAsked: Int {
        lock.lock(); defer { lock.unlock() }
        return asked
    }
}

/// A clock the test moves by hand.
final class ManualClock: MsgClock, @unchecked Sendable {
    private let lock = NSLock()
    private var nanos: UInt64 = 1_000_000_000

    func nowNanos() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        return nanos
    }

    func advance(milliseconds: Double) {
        lock.lock()
        nanos += UInt64(milliseconds * 1_000_000)
        lock.unlock()
    }
}

enum TestIds {
    /// An id as the API makes them: the prefix and 26 letters and digits, ending in `tail`.
    static func make(_ prefix: String, _ tail: String = "A") -> String {
        prefix + String(repeating: "0", count: max(0, 26 - tail.count)) + tail
    }
}

enum TestFiles {
    /// A fresh, empty folder that is removed when the test ends.
    static func folder(_ test: XCTestCase) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cg-msg-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    static func fixture(_ name: String) throws -> Data {
        let base = try XCTUnwrap(Bundle.module.resourceURL)
        return try Data(contentsOf: base.appendingPathComponent("Fixtures").appendingPathComponent(name))
    }

    static func json(_ name: String) throws -> Any {
        try JSONSerialization.jsonObject(with: fixture(name))
    }
}

enum TestImages {
    /// An image file of the given pixel size, encoded by the system (`public.png`, `public.jpeg`, `com.compuserve.gif`…).
    static func data(width: Int, height: Int, type: String = "public.png", frames: Int = 1) -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let out = NSMutableData()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let destination = CGImageDestinationCreateWithData(out, type as CFString, frames, nil) else { return Data() }
        for frame in 0..<frames {
            context.setFillColor(red: 0.1 + CGFloat(frame) * 0.2, green: 0.5, blue: 0.4, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red: 1, green: 0.8, blue: 0, alpha: 1)
            context.fill(CGRect(x: width / 4, y: height / 4, width: max(1, width / 2), height: max(1, height / 2)))
            if let image = context.makeImage() { CGImageDestinationAddImage(destination, image, nil) }
        }
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    /// Writes an image file into `folder` and returns it with the reference a manifest would carry.
    static func file(in folder: URL, width: Int, height: Int, type: String = "public.png", frames: Int = 1) -> (url: URL, data: Data, sha256: String) {
        let bytes = data(width: width, height: height, type: type, frames: frames)
        let sha = MsgDigest.sha256Hex(bytes)
        let url = folder.appendingPathComponent(sha)
        try? bytes.write(to: url)
        return (url, bytes, sha)
    }
}

extension XCTestCase {
    /// Waits until `condition` is true, running the main run loop meanwhile.
    func wait(_ seconds: Double = 5, _ what: String = "condition", until condition: () -> Bool,
              file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        XCTAssertTrue(condition(), "timed out waiting for \(what)", file: file, line: line)
    }

    /// Lets the main run loop turn for a moment.
    func spin(_ seconds: Double = 0.02) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}

// The tests compare parsed values with `==`. The module itself never does, so it doesn't carry these.

extension MsgGradient.Stop: Equatable {
    public static func == (a: MsgGradient.Stop, b: MsgGradient.Stop) -> Bool { a.color == b.color && a.at == b.at }
}

extension MsgGradient: Equatable {
    public static func == (a: MsgGradient, b: MsgGradient) -> Bool { a.angle == b.angle && a.stops == b.stops }
}

extension MsgColorValue: Equatable {
    public static func == (a: MsgColorValue, b: MsgColorValue) -> Bool {
        switch (a, b) {
        case (.token(let left), .token(let right)): return left == right
        case (.exact(let left), .exact(let right)): return left == right
        default: return false
        }
    }
}

extension MsgFillValue: Equatable {
    public static func == (a: MsgFillValue, b: MsgFillValue) -> Bool {
        switch (a, b) {
        case (.color(let left), .color(let right)): return left == right
        case (.gradient(let left), .gradient(let right)): return left == right
        case (.image(let left), .image(let right)): return left == right
        default: return false
        }
    }
}

extension MsgActionSpec.Value: Equatable {
    public static func == (a: MsgActionSpec.Value, b: MsgActionSpec.Value) -> Bool {
        switch (a, b) {
        case (.string(let left), .string(let right)): return left == right
        case (.number(let left), .number(let right)): return left == right
        case (.bool(let left), .bool(let right)): return left == right
        default: return false
        }
    }
}

extension MsgSafeAction.Target: Equatable {
    public static func == (a: MsgSafeAction.Target, b: MsgSafeAction.Target) -> Bool {
        switch (a, b) {
        case (.appPath(let left, let leftData), .appPath(let right, let rightData)): return left == right && leftData == rightData
        case (.appURL(let left), .appURL(let right)): return left == right
        case (.web(let left, let leftInApp), .web(let right, let rightInApp)): return left == right && leftInApp == rightInApp
        case (.message(let left), .message(let right)): return left == right
        case (.referralInvite(let left), .referralInvite(let right)): return left == right
        case (.custom(let left, let leftValues), .custom(let right, let rightValues)): return left == right && leftValues == rightValues
        case (.close, .close): return true
        default: return false
        }
    }
}
