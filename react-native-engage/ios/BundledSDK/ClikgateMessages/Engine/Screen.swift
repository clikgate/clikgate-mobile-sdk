import Foundation

/// Where a laid-out message sits in a window of any size (a phone, a tablet, landscape, a split or resized
/// window). Everything is in points, from the top-left corner of the window's safe area; no box ever moves.
struct MsgPlacement: Sendable {
    /// The message's own surface: its place, the sheet, the dialog's card, the whole window.
    var surfaceX = 0.0, surfaceY = 0.0, surfaceWidth = 0.0, surfaceHeight = 0.0
    /// The column the frame is laid out in, from the surface's left edge.
    var columnX = 0.0, columnWidth = 0.0
    var scale = 1.0
    /// The frame as drawn, from the surface's left edge.
    var frameX = 0.0, frameWidth = 0.0
    /// How tall the message is, and how much of it shows at once (the rest scrolls).
    var contentHeight = 0.0, viewportHeight = 0.0
    var scrolls = false
}

/// The same arithmetic on every platform:
/// - An inline message is drawn in a column of at most 600 points in the middle of its place; a full-screen
///   message and a story part in one in the middle of the window. A bottom sheet is at most 640 points wide, a
///   dialog at most 480 (24 points from each edge), both in the middle.
/// - On its column a Custom design is scaled to at most 540 points and an image banner to at most 600, centred;
///   Match my app is laid out as wide as the column.
/// - A bottom sheet is at most nine tenths of the window's height and a dialog the window's less 24 points at
///   each end; a taller message scrolls inside. A full-screen message and a story part scroll when taller than
///   the window.
enum MsgScreen {
    static let sheetWidth = 640.0
    static let dialogWidth = 480.0
    static let dialogMargin = 24.0
    static let sheetShare = 0.9
    private static let slack = 0.01

    /// The surface's width in a space `space` wide (an inline message's place; else the window).
    static func surfaceWidth(_ format: MsgFormat, space: Double) -> Double {
        switch format {
        case .bottomSheet: return min(space, sheetWidth)
        case .dialog: return max(1, min(space - 2 * dialogMargin, dialogWidth))
        default: return space
        }
    }

    /// The width a message is laid out for.
    static func column(_ format: MsgFormat, space: Double) -> Double {
        format == .bottomSheet || format == .dialog ? surfaceWidth(format, space: space) : min(space, MsgLimits.columnWidth)
    }

    /// The most of a message that shows at once in a window `height` tall.
    static func mostHeight(_ format: MsgFormat, height: Double) -> Double {
        switch format {
        case .bottomSheet: return sheetShare * height
        case .dialog: return max(0, height - 2 * dialogMargin)
        default: return height
        }
    }

    static func scrolls(_ content: Double, most: Double) -> Bool { content > most + slack }

    /// A message of `format` and `mode` whose frame is `frameHeight` units tall, in a space `space` wide (an inline
    /// message's place; else the window) and a window `height` tall.
    static func place(_ format: MsgFormat, mode: MsgDesignMode, space: Double, height: Double, frameHeight: Double) -> MsgPlacement {
        var at = MsgPlacement()
        at.surfaceWidth = surfaceWidth(format, space: space)
        at.columnWidth = column(format, space: space)
        at.scale = mode.usesDesignFrame ? min(at.columnWidth, mode.maxWidth) / MsgLimits.designWidth : 1
        at.frameWidth = mode.usesDesignFrame ? MsgLimits.designWidth * at.scale : at.columnWidth
        at.contentHeight = frameHeight * at.scale
        at.columnX = (at.surfaceWidth - at.columnWidth) / 2
        at.frameX = at.columnX + (at.columnWidth - at.frameWidth) / 2
        let most = mostHeight(format, height: height)
        at.scrolls = !format.isInline && scrolls(at.contentHeight, most: most)
        at.viewportHeight = at.scrolls ? most : at.contentHeight
        if format == .fullScreen { at.viewportHeight = height }
        at.surfaceHeight = at.viewportHeight
        if !format.isInline {
            at.surfaceX = (space - at.surfaceWidth) / 2
            at.surfaceY = format == .bottomSheet ? height - at.surfaceHeight : format == .dialog ? (height - at.surfaceHeight) / 2 : 0
        }
        return at
    }
}

extension MsgSurfaceLayout {
    /// The colour around the frame where its surface is wider or taller than it: a slide's or a story part's own
    /// background; else the root container's own colour; else `surface` (the theme's, for a message that shows over
    /// the app; nil for an inline one, where the app's screen shows).
    func fill(else surface: MsgColor?) -> MsgColor? {
        if let own = background { return own }
        if case .color(let color)? = boxes.first?.style.background { return color }
        return surface
    }
}
