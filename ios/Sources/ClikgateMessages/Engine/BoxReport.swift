import Foundation

/// One block as it was drawn, in the form the preview service compares with the design: its box in device units
/// from the screenshot's top-left corner, its resolved colours and how its text was set.
///
/// The same engine and the same views draw on phones and in the preview harness; this is how they say what they
/// drew. Anything the SDK adds around a message (a close button, a sheet's handle, a carousel's dots) is reported
/// with an id that starts with `$` and the type `chrome`.
struct MsgReportedBox: Sendable {
    var id: String
    var type: String
    var x: Double, y: Double, w: Double, h: Double
    var z = 0
    /// `#RRGGBB` / `#RRGGBBAA`, or `gradient` / `image` for other fills; nil when there is none.
    var background: String?
    var borderColor: String?
    var borderWidth = 0.0
    var cornerRadius = 0.0
    /// The block's own opacity, not multiplied by its containers'.
    var opacity = 1.0
    /// A gradient fill's angle and stops (`background` is then `gradient`).
    var gradient: MsgGradient?
    /// The block's shadow, in device units.
    var shadow: MsgShadow?
    var textColor: String?
    var lines: Int?
    /// The widest line.
    var textWidth: Double?
    var fontSize: Double?
    var fontWeight: Int?
    /// True if any text was cut. The engine never cuts text, so this is only ever set by a view that had to.
    var truncated = false

    /// A box of the surface, moved to `origin` and scaled to device units.
    init(_ box: MsgBox, scale: Double, originX: Double = 0, originY: Double = 0) {
        id = box.id
        type = box.kind.name
        x = originX + box.x * scale
        y = originY + box.y * scale
        w = box.w * scale
        h = box.h * scale
        z = box.z
        switch box.style.background {
        case .color(let color): background = color.hex
        case .gradient(let fill):
            background = "gradient"
            gradient = fill
        case .image: background = "image"
        case nil: background = nil
        }
        if box.style.borderWidth > 0 {
            borderColor = box.style.borderColor?.hex
            borderWidth = box.style.borderWidth * scale
        }
        cornerRadius = box.radius * scale
        opacity = box.style.opacity
        if let drawn = box.style.shadow, drawn.color != nil {
            shadow = MsgShadow(x: drawn.x * scale, y: drawn.y * scale, blur: drawn.blur * scale, spread: drawn.spread * scale, color: drawn.color)
        }
        if box.kind.isText || box.kind.isLabel || box.kind == .icon || box.kind == .countdown {
            textColor = box.style.color?.hex
        }
        if let text = box.text {
            lines = text.count
            textWidth = text.widest * scale
            fontSize = box.fontSize.map { $0 * scale }
            fontWeight = box.style.fontWeight
        } else if box.kind == .countdown {
            fontSize = box.fontSize.map { $0 * scale }
            fontWeight = box.style.fontWeight
        }
    }

    /// Something the SDK drew around the message.
    init(chrome name: String, x: Double, y: Double, w: Double, h: Double) {
        id = name.hasPrefix("$") ? name : "$" + name
        type = "chrome"
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    /// The box as a JSON object, with the preview protocol's field names.
    var json: [String: Any] {
        var out: [String: Any] = [
            "id": id, "type": type, "x": Self.rounded(x), "y": Self.rounded(y), "w": Self.rounded(w), "h": Self.rounded(h),
            "z": z, "border_width": Self.rounded(borderWidth), "corner_radius": Self.rounded(cornerRadius),
            "opacity": opacity, "truncated": truncated,
        ]
        out["background"] = background ?? NSNull()
        out["border_color"] = borderColor ?? NSNull()
        out["text_color"] = textColor ?? NSNull()
        out["lines"] = lines ?? NSNull()
        out["text_width"] = textWidth.map(Self.rounded) ?? NSNull()
        out["font_size"] = fontSize.map(Self.rounded) ?? NSNull()
        out["font_weight"] = fontWeight ?? NSNull()
        if let gradient = gradient {
            var stops: [[String: Any]] = []
            for stop in gradient.stops { stops.append(["color": stop.color.hex, "offset": stop.at]) }
            out["gradient"] = ["type": "linear", "angle": gradient.angle, "stops": stops] as [String: Any]
        }
        if let shadow = shadow, let color = shadow.color {
            out["shadow"] = ["color": color.hex, "x": Self.rounded(shadow.x), "y": Self.rounded(shadow.y), "blur": Self.rounded(shadow.blur),
                             "spread": Self.rounded(shadow.spread)] as [String: Any]
        }
        return out
    }

    private static func rounded(_ value: Double) -> Double { (value * 1_000).rounded() / 1_000 }
}

extension MsgSurfaceLayout {
    /// Every block's box in device units, with the surface's top-left corner at `originX`, `originY`.
    func reportedBoxes(originX: Double = 0, originY: Double = 0) -> [MsgReportedBox] {
        boxes.map { MsgReportedBox($0, scale: scale, originX: originX, originY: originY) }
    }
}
