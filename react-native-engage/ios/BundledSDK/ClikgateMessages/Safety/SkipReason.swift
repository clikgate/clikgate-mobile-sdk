import Foundation

/// Why a message was not shown.
///
/// ``code`` is the `reason` sent with an `inapp_render_skipped` event: lowercase letters, digits and `_`, at
/// most 40 characters. The same codes are used on every platform, so a reason means the same thing in the
/// dashboard whichever SDK reported it. Add a case here before using a new reason anywhere.
@_spi(ClikgateBlocks) public enum MsgSkipReason: Int, Error, Sendable {
    // Content this SDK version doesn't understand. The message is left out; nothing is drawn.
    case schemaVersionUnsupported
    case invalidLayout
    case unknownBlock
    case unknownField
    case unknownStyle
    case unknownIcon
    case unknownAction
    case limitExceeded
    case textMissing

    // Actions
    /// A button or tap would open something outside the allowed schemes and domains.
    case actionUnsafe
    /// A button names something this app can't do (an unregistered custom action, a link that isn't active).
    case actionUnavailable
    /// Carrying out an action that passed the check failed: nothing in the app or on the phone opened it.
    case actionFailed

    // Images
    case assetMissing
    /// The stored file no longer matches its checksum. It is deleted and downloaded again.
    case assetCorrupt
    /// Live messages already fill the image store, so this message's images can't be kept.
    case assetStoreFull
    case imageDecodeFailed
    case imageTooLarge
    case imageFormatUnsupported
    case memoryLow
    /// An allocation failed in message code and was caught. A platform that can't catch one (this one) reports
    /// ``memoryLow`` when an image doesn't fit; the code is here so every platform has the same list.
    case outOfMemory

    // Layout and drawing
    /// Getting the message ready didn't finish in time (a busy phone). It is tried again later.
    case prepareTimeout
    /// The layout itself ran out of time.
    case layoutTimeout
    case layoutFailed
    case renderFailed
    case renderTimeout
    /// No window to show an overlay in (no foreground scene, or the scene went away).
    case hostUnavailable
    /// The message doesn't carry a valid signature of the organisation's own key for this app, mode and time, or
    /// it is an older version than one this phone has seen.
    case signatureInvalid

    // Safety stops
    /// The app ended while a message was being drawn on earlier launches; drawing is paused for a day.
    case previousCrash
    /// Too many failures in this session; the module stays off until the next launch.
    case circuitOpen
    case faultInjected
    case internalError
    /// A question or a reveal, which only an app with the blocks add-on draws (the block's type is the detail).
    /// Checked before anything else.
    case blockNotDrawn

    /// The codes, in the order of the cases above.
    static let codes = """
        schema_version_unsupported invalid_layout unknown_block unknown_field unknown_style unknown_icon unknown_action limit_exceeded text_missing action_unsafe action_unavailable action_failed asset_missing asset_corrupt asset_store_full image_decode_failed \
        image_too_large image_format_unsupported memory_low out_of_memory prepare_timeout layout_timeout layout_failed render_failed render_timeout host_unavailable signature_invalid previous_crash circuit_open fault_injected internal_error block_not_drawn
        """

    /// The `reason` as it is sent and logged.
    var code: String { MsgWords.word(rawValue, in: Self.codes) }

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
    /// More about why it wasn't shown, where the reason alone doesn't say (which part of the signature check).
    var detail: String?
    /// The flow grant that brought the message to this person (`fgr_…`), when one did.
    var grant: String?

    /// What this person's views, taps and answers of the message are counted under: the message, or this grant of it.
    var counted: String { id + (grant ?? "") }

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

    static let signature = MsgSite("message.signature")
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
    static let localValues = MsgSite("values.fill")
    static let storyOpen = MsgSite("story.open")
    static let storyPart = MsgSite("story.part")

    /// Every guarded step. The fault tests walk this list, so a step that isn't listed isn't proven safe.
    static var all: [MsgSite] {
        [.signature, .parse, .actionCheck, .actionRun, .assetRead, .assetWrite, .imageDecode, .style,
         .textMeasure, .layout, .surfaceBuild, .componentMake, .placeAttach, .overlayPresent, .overlayLayout,
         .carouselPage] + extra
    }

    /// Steps added by the parts built on top of the core (block components, formats, events). Append here.
    static let extra: [MsgSite] = [.localValues, .storyOpen, .storyPart]
}
