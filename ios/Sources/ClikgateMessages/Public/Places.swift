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
    private var heightListener: ((CGFloat, Bool) -> Void)?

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
        heightListener?(height, moves)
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

    /// For a wrapper that lays the place out itself (React Native, Flutter): `listener` is called each time the
    /// place's height changes (0: it has nothing to show), with whether the place animates to it.
    @_spi(ClikgateWrapper) public func onHeight(_ listener: ((_ height: CGFloat, _ moving: Bool) -> Void)?) {
        heightListener = listener
    }

    /// For a wrapper whose own code around the place failed: what the place shows is taken down and reported as
    /// not shown, once, for `reason` (one of the shared reasons, such as `render_failed`; a failed draw for
    /// anything else), like any failure of a message. The place then shows what else it may.
    @_spi(ClikgateWrapper) public func fail(_ reason: String = "render_failed") {
        MsgPresenter.shared.failed(slot, reason: reason)
    }

    /// For a wrapper that keeps the screens beneath the current one in the window (a stack of screens): the place
    /// counts a view only while its own screen, the `screen` it was made with, is the current one
    /// (`ClikgateMessages.setScreen(_:)`). Both must be known: a place made without a screen counts as before,
    /// and so does every place while the app has named no screen.
    @_spi(ClikgateWrapper) public func countOnlyOnItsScreen() {
        slot.screenOnly = screen
    }

    /// For a wrapper that takes the place out of its screen and puts it back as it pleases (its view tree is made
    /// again, a tab is switched, a list is pulled to refresh): a place with the same name and the same messages
    /// that is back within five seconds goes on with the showing this one left, so a view is counted once and
    /// the limits are used once. Call it on each place the wrapper makes.
    @_spi(ClikgateWrapper) public func keepShowing() {
        place.onLeave = { [slot] in MsgPresenter.shared.keepShowing(of: slot) }
    }
}

/// The state behind a SwiftUI place.
///
/// Whatever changes it (a message was prepared, the place measured its height) may happen while SwiftUI is making
/// or updating the place's view, when nothing may be published. So the values change at once and SwiftUI is told
/// on the next turn of the main thread, never inside the call that brought the change.
@MainActor
final class MsgPlaceModel: ObservableObject {
    nonisolated let objectWillChange = ObservableObjectPublisher()
    private(set) var prepared: MsgPrepared?
    /// A row of story circles to show instead of a message.
    private(set) var row: UIView?
    private(set) var height: CGFloat = 0
    let slot: MsgSlot

    init(key: String, screen: String?) {
        slot = MsgSlot(key: key)
        let window = MsgPresenter.window(key: false)
        // A new place: the scene's width less the usual margins, until it has a width of its own
        slot.guessWidth = max(1, (window?.bounds.width ?? UIScreen.main.bounds.width) - 32)
        slot.deliver = { [weak self] prepared in
            // The height the message will take: its slides, and under them the dots or the counter of a carousel
            var height = CGFloat(prepared?.surfaces.first?.pointHeight ?? 0)
            if let carousel = prepared?.layout.carousel, carousel.indicator != .none, (prepared?.surfaces.count ?? 0) > 1 {
                height += MsgCarouselIndicator.height
            }
            self?.prepared = prepared
            self?.change(height, moves: false)
        }
        slot.deliverRow = { [weak self] row, height in
            self?.row = row
            self?.change(height, moves: false)
        }
        if MsgPattern.isKey(key) { MsgPresenter.shared.register(slot, screen: screen) }
    }

    /// Takes a new height and tells SwiftUI on the next turn (animated when the place `moves`).
    private func change(_ height: CGFloat, moves: Bool) {
        self.height = height
        MsgMain.async { [weak self] in
            withAnimation(moves ? .easeInOut(duration: MsgPlaceView.animationSeconds) : nil) { self?.objectWillChange.send() }
        }
    }

    func attach(_ place: MsgPlaceView) {
        place.onHeightChange = { [weak self] height, moves in
            guard let self = self, abs(self.height - height) > 0.25 else { return }
            self.change(height, moves: moves)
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
        if model.prepared != nil || model.row != nil {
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
