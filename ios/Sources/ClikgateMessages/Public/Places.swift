@preconcurrency import Combine
import SwiftUI
import UIKit

/// A named place in a UIKit screen where inline banners, cards and carousels appear (for example `home_top`).
///
/// Put it in a stack view, a table or collection view cell, or anywhere with Auto Layout. While no message is
/// eligible it is hidden and takes no space, so a stack view leaves no gap. When one becomes eligible it appears in
/// one step, already laid out with its images, and animates in (not with Reduce Motion).
@MainActor
public final class ClikgatePlaceView: UIView {
    public let key: String
    let place = MsgPlaceView()
    let slot: MsgSlot
    private let screen: String?

    /// `key`: lowercase letters, digits and `_`, starting with a letter. `screen`: the screen it sits on, for the
    /// dashboard's list of places.
    public init(key: String, screen: String? = nil) {
        self.key = key
        self.screen = screen
        slot = MsgSlot(key: key)
        super.init(frame: .zero)
        isHidden = true
        clipsToBounds = true
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        addSubview(place)
        slot.place = place
        place.onHeightChange = { [weak self] height, moves in self?.heightChanged(height, moves) }
        place.onWidthChange = { [weak self] _ in
            guard let self = self else { return }
            MsgPresenter.shared.widthChanged(self.slot)
        }
        place.onAttach = { [weak self] in
            guard let self = self, MsgPattern.isKey(self.key) else { return }
            self.slot.guessWidth = self.availableWidth
            MsgPresenter.shared.register(self.slot, screen: self.screen)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The width a message gets: the view's own, or its container's while it is still hidden.
    private var availableWidth: CGFloat {
        if bounds.width > 1 { return bounds.width }
        guard let parent = superview else { return 0 }
        return max(0, parent.bounds.width - parent.layoutMargins.left - parent.layoutMargins.right)
    }

    private func heightChanged(_ height: CGFloat, _ moves: Bool) {
        isHidden = height <= 0
        invalidateIntrinsicContentSize()
        guard moves else { return superview?.setNeedsLayout() ?? () }
        UIView.animate(withDuration: MsgPlaceView.animationSeconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.superview?.layoutIfNeeded()
        }
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: place.currentHeight) }

    public override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: place.currentHeight) }

    public override func layoutSubviews() {
        super.layoutSubviews()
        slot.guessWidth = availableWidth
        place.frame = CGRect(x: 0, y: 0, width: bounds.width, height: place.currentHeight)
    }
}

/// The state behind a SwiftUI place.
@MainActor
final class MsgPlaceModel: ObservableObject {
    /// Tells SwiftUI before either value below changes (one publisher, no wrapper per value).
    nonisolated let objectWillChange = ObservableObjectPublisher()
    var prepared: MsgPrepared? { willSet { objectWillChange.send() } }
    var height: CGFloat = 0 { willSet { objectWillChange.send() } }
    let slot: MsgSlot

    init(key: String, screen: String?) {
        slot = MsgSlot(key: key)
        let window = MsgPresenter.window(key: false)
        // A new place: the scene's width less the usual margins, until it has a width of its own
        slot.guessWidth = max(1, (window?.bounds.width ?? UIScreen.main.bounds.width) - 32)
        slot.deliver = { [weak self] prepared in
            guard let self = self else { return }
            self.height = CGFloat(prepared?.surfaces.first?.pointHeight ?? 0)
            self.prepared = prepared
        }
        if MsgPattern.isKey(key) { MsgPresenter.shared.register(slot, screen: screen) }
    }

    func attach(_ place: MsgPlaceView) {
        place.onHeightChange = { [weak self] height, moves in
            guard let self = self, abs(self.height - height) > 0.25 else { return }
            if moves {
                withAnimation(.easeInOut(duration: MsgPlaceView.animationSeconds)) { self.height = height }
            } else {
                self.height = height
            }
        }
        place.onWidthChange = { [weak self] width in
            guard let self = self else { return }
            self.slot.guessWidth = width
            MsgPresenter.shared.widthChanged(self.slot)
        }
        MsgPresenter.shared.mount(slot, place: place)
    }
}

@MainActor
struct MsgPlaceRepresentable: UIViewRepresentable {
    let model: MsgPlaceModel

    func makeUIView(context: Context) -> MsgPlaceView {
        let place = MsgPlaceView()
        model.attach(place)
        return place
    }

    func updateUIView(_ uiView: MsgPlaceView, context: Context) {}
}

/// A named place in a SwiftUI screen where inline banners, cards and carousels appear:
///
/// ```swift
/// VStack(spacing: 12) {
///     Header()
///     ClikgatePlace("home_top")
///     Balance()
/// }
/// ```
///
/// While no message is eligible it renders nothing at all (a stack adds no spacing for it). When one is ready it
/// appears in one step, laid out with its images, and animates in (not with Reduce Motion).
@available(iOS 14.0, *)
public struct ClikgatePlace: View {
    @StateObject private var model: MsgPlaceModel

    /// `key`: lowercase letters, digits and `_`, starting with a letter. `screen`: the screen it sits on, for the
    /// dashboard's list of places.
    public init(_ key: String, screen: String? = nil) {
        _model = StateObject(wrappedValue: MsgPlaceModel(key: key, screen: screen))
    }

    public var body: some View {
        if model.prepared != nil {
            MsgPlaceRepresentable(model: model).frame(height: model.height)
        }
    }
}

extension View {
    /// Lets in-app messages show over this view's scene (bottom sheets, dialogs, full-screen). Put it on the root
    /// view once.
    public func clikgateMessages() -> some View {
        onAppear { ClikgateMessages.attach() }
    }

    /// Reports the screen this view is, by name, when it appears (for pop-up messages "on screen X" and quiet
    /// screens).
    public func clikgateScreen(_ name: String) -> some View {
        onAppear { ClikgateMessages.setScreen(name) }
    }
}
