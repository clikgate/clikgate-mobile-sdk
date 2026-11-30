import Foundation

/// Why a message was not shown.
///
/// The raw value is the `reason` sent with an `inapp_render_skipped` event: lowercase letters, digits and `_`, at
/// most 40 characters. The same codes are used on every platform, so a reason means the same thing in the
/// dashboard whichever SDK reported it. Add a case here before using a new reason anywhere.
enum MsgSkipReason: String, Error, Sendable, CaseIterable {
    // Content this SDK version doesn't understand. The message is left out; nothing is drawn.
    case schemaVersionUnsupported = "schema_version_unsupported"
    case invalidLayout = "invalid_layout"
    case unknownBlock = "unknown_block"
    case unknownField = "unknown_field"
    case unknownStyle = "unknown_style"
    case unknownIcon = "unknown_icon"
    case unknownAction = "unknown_action"
    case limitExceeded = "limit_exceeded"
    case textMissing = "text_missing"

    // Actions
    /// A button or tap would open something outside the allowed schemes and domains.
    case actionUnsafe = "action_unsafe"
    /// A button names something this app can't do (an unregistered custom action, a link that isn't active).
    case actionUnavailable = "action_unavailable"
    /// Carrying out an action that passed the check failed: nothing in the app or on the phone opened it.
    case actionFailed = "action_failed"

    // Images
    case assetMissing = "asset_missing"
    /// The stored file no longer matches its checksum. It is deleted and downloaded again.
    case assetCorrupt = "asset_corrupt"
    /// Live messages already fill the image store, so this message's images can't be kept.
    case assetStoreFull = "asset_store_full"
    case imageDecodeFailed = "image_decode_failed"
    case imageTooLarge = "image_too_large"
    case imageFormatUnsupported = "image_format_unsupported"
    case memoryLow = "memory_low"
    /// An allocation failed in message code and was caught. A platform that can't catch one (this one) reports
    /// ``memoryLow`` when an image doesn't fit; the code is here so every platform has the same list.
    case outOfMemory = "out_of_memory"

    // Layout and drawing
    /// Getting the message ready didn't finish in time (a busy phone). It is tried again later.
    case prepareTimeout = "prepare_timeout"
    /// The layout itself ran out of time.
    case layoutTimeout = "layout_timeout"
    case layoutFailed = "layout_failed"
    case renderFailed = "render_failed"
    case renderTimeout = "render_timeout"
    /// No window to show an overlay in (no foreground scene, or the scene went away).
    case hostUnavailable = "host_unavailable"

    // Safety stops
    /// The app ended while a message was being drawn on earlier launches; drawing is paused for a day.
    case previousCrash = "previous_crash"
    /// Too many failures in this session; the module stays off until the next launch.
    case circuitOpen = "circuit_open"
    case faultInjected = "fault_injected"
    case internalError = "internal_error"

    /// Failures that point at the renderer on this phone (rather than at one message's content). Three of them in
    /// a session switch the module off until the next launch.
    var countsAgainstRenderer: Bool {
        switch self {
        case .layoutTimeout, .layoutFailed, .renderFailed, .renderTimeout, .internalError: return true
        default: return false
        }
    }

    /// Turns anything thrown inside guarded code into a reason.
    static func from(_ error: Error) -> MsgSkipReason {
        (error as? MsgSkipReason) ?? .internalError
    }
}

/// A message named by its internal ids, for reports and logs. Never carries text, images or anything personal.
///
/// A reference type: it is handed to every guarded step and every report, so sharing one is cheaper than copying.
final class MsgRef: @unchecked Sendable {
    let id: String
    let version: Int?
    let variant: String?
    var placeKey: String?
    let isPreview: Bool

    init(id: String, version: Int? = nil, variant: String? = nil, placeKey: String? = nil, isPreview: Bool = false) {
        self.id = id
        self.version = version
        self.variant = variant
        self.placeKey = placeKey
        self.isPreview = isPreview
    }
}

/// A named step of the message module that runs inside the guard. Tests inject faults by site, and reports say
/// which step failed. Add a site for every new guarded step and list it in ``MsgSite/all``.
struct MsgSite: RawRepresentable, Hashable, Sendable {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(_ name: String) { rawValue = name }

    static let manifestVerify = MsgSite("manifest.verify")
    static let parse = MsgSite("layout.parse")
    static let actionCheck = MsgSite("action.check")
    static let actionRun = MsgSite("action.run")
    static let assetRead = MsgSite("asset.read")
    static let assetWrite = MsgSite("asset.write")
    static let imageDecode = MsgSite("image.decode")
    static let style = MsgSite("layout.style")
    static let textMeasure = MsgSite("layout.text")
    static let layout = MsgSite("layout.boxes")
    static let surfaceBuild = MsgSite("surface.build")
    static let componentMake = MsgSite("surface.component")
    static let placeAttach = MsgSite("place.attach")
    static let overlayPresent = MsgSite("overlay.present")
    static let overlayLayout = MsgSite("overlay.layout")
    static let carouselPage = MsgSite("carousel.page")

    /// Every guarded step. The fault tests walk this list, so a step that isn't listed isn't proven safe.
    static var all: [MsgSite] {
        [.manifestVerify, .parse, .actionCheck, .actionRun, .assetRead, .assetWrite, .imageDecode, .style,
         .textMeasure, .layout, .surfaceBuild, .componentMake, .placeAttach, .overlayPresent, .overlayLayout,
         .carouselPage] + extra
    }

    /// Steps added by the parts built on top of the core (block components, formats, events). Append here.
    static let extra: [MsgSite] = []
}
