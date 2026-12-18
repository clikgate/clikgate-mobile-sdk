import UIKit

/// What an add-on that draws optional blocks does on screen: the views of its blocks' boxes, and what they need
/// once all of a surface's views are made. The add-on itself takes this part too.
@_spi(ClikgateBlocks) @MainActor public protocol MsgBlockStage: AnyObject {
    /// The view of a box of one of its blocks or parts (`ordinary`: the view Engage makes for a box of its kind), or
    /// nil for the ordinary one.
    func view(_ box: MsgBox, _ surface: MsgSurfaceDrawing, _ ordinary: () throws -> UIView) throws -> UIView?

    /// Every view of `surface` is made (when it is first built, and after ``MsgSurfaceDrawing/show(_:)``).
    func built(_ surface: MsgSurfaceDrawing)
}

/// A message (or one carousel slide) as views, as an add-on sees it.
@_spi(ClikgateBlocks) @MainActor public protocol MsgSurfaceDrawing: AnyObject {
    /// What is drawn: the surface of the message, or of the state its add-on's block is in now.
    var surface: MsgSurfaceLayout { get }
    /// Holds the views of the boxes, at the size of the layout.
    var content: UIView { get }
    /// The view of each box, in the order of the surface's boxes.
    var blockViews: ContiguousArray<UIView> { get }
    /// In a story, holds the part's time (true) from the first touch of a question, and starts it again (false)
    /// once the thank-you is up; nil anywhere else.
    var onHold: ((Bool) -> Void)? { get }
    /// True for a preview: what it does counts for nothing, and it is tried again from the start.
    var isPreview: Bool { get }
    /// Shows `other`, the same message with its add-on's block in another state, in place of what is shown: the
    /// same frame, new views for its boxes.
    func show(_ other: MsgSurfaceLayout) throws
    /// The words of a text id, as they are shown.
    func words(_ id: String?) -> String?
    /// An event of the add-on's block, with `fields`; `remember` 1 keeps that the message was revealed, 2 that its
    /// question was answered (by the grant it came with, else by the message). A preview leaves nothing behind.
    func record(_ type: String, _ fields: [String: Any], remember: Int)
    /// True when the message was revealed before on this phone (`kind` 1) or its question answered (2).
    func remembers(_ kind: Int) -> Bool
}

/// The view of one box, as an add-on sees it.
@_spi(ClikgateBlocks) @MainActor public protocol MsgBoxDrawing: AnyObject {
    var box: MsgBox { get }
    /// Called when it is tapped (or activated by a screen reader, Switch Control or a story's touch).
    var onTap: ((MsgBox) -> Void)? { get set }
    /// Its text in `color` (a part that is chosen), or in the colours it was made with (nil).
    func recolor(_ color: CGColor?)
}

extension MsgBlockHost {
    /// Installs `addOn`, made for the Clikgate Engage of `version`: false, and nothing changes, when that isn't this
    /// one. Messages already asked for without its blocks are asked for once more. Any thread.
    @_spi(ClikgateBlocks) public static func install(_ addOn: MsgBlockAddOn, builtFor version: String) -> Bool {
        guard version == MsgAddOn.version else { return false }
        // (Two installs at once from two threads may both ask again: harmless)
        let first = installed == nil
        if first { installed = addOn }
        // (Through the manifest's hourly cap and its wait after a failure)
        if first { MsgMain.async { if let p = MsgPresenter.live, p.checker.askAgain() { p.fetch() } } }
        return true
    }
}
