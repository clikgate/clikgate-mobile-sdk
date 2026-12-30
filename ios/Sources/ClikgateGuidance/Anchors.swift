import ObjectiveC
import SwiftUI
import UIKit

/// The parts of the app's screens that guidance may point at: each one a view the developer named once.
///
/// The add-on knows a named view's place on the screen and whether it can be seen, and nothing else: it reads no
/// text, no pixels and no other view. A name is lowercase letters, digits and `_`, starting with a letter, at most
/// 60 characters (`deposit_button`); a view given any other name isn't an anchor.
@MainActor
final class GuidanceAnchors {
    static let shared = GuidanceAnchors()

    private final class Entry {
        weak var view: UIView?
        let name: String
        init(_ view: UIView, _ name: String) { self.view = view; self.name = name }
    }

    private var entries: [Entry] = []
    /// Called when a view was named or un-named (the set of anchors may have changed).
    var onChange: (() -> Void)?

    nonisolated static func isName(_ name: String) -> Bool {
        guard let first = name.utf8.first, first >= 97, first <= 122, name.utf8.count <= 60 else { return false }
        return name.utf8.allSatisfy { ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 95 }
    }

    func set(_ view: UIView, _ name: String?) {
        entries.removeAll { $0.view == nil || $0.view === view }
        if let name = name, Self.isName(name) { entries.append(Entry(view, name)) }
        onChange?()
    }

    func name(of view: UIView) -> String? {
        entries.first { $0.view === view }?.name
    }

    /// Where the anchor `name` is, in its window's coordinates, when it can be seen: in a window, not hidden (nor
    /// anything it sits in), not see-through, with a size, and at least half inside the window. Of several views
    /// with one name, the first that can be seen. Nil: the anchor isn't on the screen.
    func frame(_ name: String, in window: UIWindow?) -> CGRect? {
        for entry in entries where entry.name == name {
            guard let view = entry.view, let own = view.window, window == nil || own === window else { continue }
            var seen = true
            var up: UIView? = view
            while let v = up {
                if v.isHidden || v.alpha < 0.01 { seen = false }
                up = v.superview
            }
            let frame = view.convert(view.bounds, to: nil), inside = frame.intersection(own.bounds)
            guard seen, frame.width >= 1, frame.height >= 1, !inside.isNull,
                  inside.width * inside.height * 2 >= frame.width * frame.height else { continue }
            return frame
        }
        return nil
    }

    /// The names of the anchors that are in a window now, sorted, each once (for the dashboard's list in Test mode).
    func present() -> [String] {
        Array(Set(entries.compactMap { $0.view?.window == nil ? nil : $0.name })).sorted()
    }
}

extension UIView {
    /// Names this view as a place guidance (a tooltip, a spotlight, a coach mark) may point at:
    ///
    ///     depositButton.clikgateAnchor = "deposit_button"
    ///
    /// Lowercase letters, digits and `_`, starting with a letter, at most 60 characters. Set it once, when the view
    /// is made; nil takes the name away. Naming a view shows nothing by itself.
    @MainActor public var clikgateAnchor: String? {
        get { GuidanceAnchors.shared.name(of: self) }
        set { GuidanceAnchors.shared.set(self, newValue) }
    }
}

/// A view of no size of its own, laid behind a SwiftUI view: its frame is the SwiftUI view's.
private struct AnchorProbe: UIViewRepresentable {
    let name: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        if GuidanceAnchors.shared.name(of: view) != name { GuidanceAnchors.shared.set(view, name) }
    }
}

extension View {
    /// Names this view as a place guidance (a tooltip, a spotlight, a coach mark) may point at:
    ///
    ///     Button("Deposit") { … }.clikgateAnchor("deposit_button")
    ///
    /// Lowercase letters, digits and `_`, starting with a letter, at most 60 characters. It changes nothing about
    /// how the view looks or is laid out.
    public func clikgateAnchor(_ name: String) -> some View {
        background(AnchorProbe(name: name))
    }
}
