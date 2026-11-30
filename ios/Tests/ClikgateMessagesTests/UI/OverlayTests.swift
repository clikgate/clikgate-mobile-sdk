import UIKit
import XCTest
@testable import ClikgateMessages

@MainActor
final class OverlayTests: XCTestCase {
    private func host(_ stage: Stage) throws -> MsgOverlayHost {
        try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
    }

    /// Prepares a message of `format` for the overlay's width and presents it.
    @discardableResult
    private func present(_ stage: Stage, format: String, content: [String: Any]? = nil, animated: Bool = false,
                         causes: Locked<[MsgDismissCause]> = Locked([])) throws -> MsgOverlayHost {
        let host = try host(stage)
        let style = try XCTUnwrap(MsgOverlayStyle(XCTUnwrap(MsgFormat(rawValue: format))))
        let prepared = try XCTUnwrap(stage.prepare(self, content ?? stage.cardContent(), format: format, width: host.contentWidth(for: style)))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        let request = MsgOverlayRequest(style: style, message: stage.message, rules: prepared.layout.dismiss, surface: surface, backdrop: .white,
                                        onDismiss: { causes.value.append($0) })
        XCTAssertTrue(host.present(request, animated: animated))
        host.controller?.view.layoutIfNeeded()
        return host
    }

    private func keyboard(_ name: Notification.Name, height: CGFloat) {
        let screen = UIScreen.main.bounds
        let frame = CGRect(x: 0, y: screen.maxY - height, width: screen.width, height: height)
        NotificationCenter.default.post(name: name, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame), UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
            UIResponder.keyboardAnimationCurveUserInfoKey: 7,
        ])
    }

    // MARK: Where each format sits

    func testABottomSheetSitsAtTheBottomInItsOwnWindow() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "bottom_sheet")
        let controller = try XCTUnwrap(host.controller), window = try XCTUnwrap(host.window)
        let bounds = controller.view.bounds
        XCTAssertTrue(host.isPresenting)
        XCTAssertFalse(window.isHidden)
        XCTAssertTrue(window.windowScene === stage.scene)
        XCTAssertGreaterThan(window.windowLevel.rawValue, stage.window.windowLevel.rawValue)
        XCTAssertFalse(window.isKeyWindow, "the app keeps the key window, and with it its keyboard and first responder")
        XCTAssertEqual(controller.card.frame.maxY, bounds.maxY, accuracy: 0.5)
        XCTAssertEqual(controller.card.frame.midX, bounds.midX, accuracy: 0.5)
        XCTAssertLessThanOrEqual(controller.card.frame.width, MsgOverlayMetrics.sheetMaxWidth + 0.5)
        XCTAssertEqual(controller.scrim.frame, bounds)
        XCTAssertNotNil(controller.handle, "a sheet that can be swiped away shows a handle")
        XCTAssertNotNil(controller.closeButton)
        XCTAssertTrue(stage.ambient.overlayIsOpen)
        XCTAssertTrue(controller.card.accessibilityViewIsModal)
    }

    func testADialogIsCentredAndNoWiderThanItsLimit() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "dialog")
        let controller = try XCTUnwrap(host.controller)
        let bounds = controller.view.bounds
        XCTAssertEqual(controller.card.frame.midX, bounds.midX, accuracy: 0.5)
        XCTAssertEqual(controller.card.frame.width, min(bounds.width - 48, 400), accuracy: 0.5)
        XCTAssertEqual(controller.card.frame.midY, bounds.midY, accuracy: max(1, controller.view.safeAreaInsets.top))
        XCTAssertNil(controller.handle)
        XCTAssertEqual(host.contentWidth(for: .dialog), min(bounds.width - 48, 400), accuracy: 0.5)
    }

    func testAFullScreenMessageCoversTheScreenAndAlwaysHasACloseButton() throws {
        let stage = Stage(self)
        var content = stage.cardContent()
        content["dismiss"] = ["close_button": false, "tap_outside": true, "swipe": true]   // the layout tries to leave it out
        let host = try present(stage, format: "full_screen", content: content)
        let controller = try XCTUnwrap(host.controller)
        XCTAssertEqual(controller.card.frame, controller.view.bounds)
        let button = try XCTUnwrap(controller.closeButton)
        XCTAssertFalse(button.isHidden)
        XCTAssertGreaterThan(button.alpha, 0.9)
        XCTAssertEqual(button.bounds.size, CGSize(width: 32, height: 32))
        XCTAssertTrue(controller.view.bounds.contains(button.convert(button.bounds, to: controller.view)))
        // 32 points to look at, 44 to touch
        XCTAssertTrue(button.point(inside: CGPoint(x: -5, y: -5), with: nil))
        XCTAssertFalse(button.point(inside: CGPoint(x: -20, y: 0), with: nil))
        XCTAssertEqual(button.accessibilityTraits, .button)
        XCTAssertFalse((button.accessibilityLabel ?? "").isEmpty)
        // The way back is never blocked: an edge swipe is there to close it
        XCTAssertTrue(controller.view.gestureRecognizers?.contains { $0 is UIScreenEdgePanGestureRecognizer } ?? false)
    }

    func testAMessageTallerThanTheScreenScrollsInsideItsCard() throws {
        let stage = Stage(self)
        var content = stage.cardContent(picture: false)
        var root = content["root"] as! [String: Any]
        root["children"] = (0..<14).map { stage.block("t\($0)", "text", ["text": "t_body", "style": ["font_size": 40]]) }
        content["root"] = root
        let host = try present(stage, format: "dialog", content: content)
        let controller = try XCTUnwrap(host.controller)
        let surface = try XCTUnwrap(controller.surface)
        XCTAssertGreaterThan(surface.bounds.height, controller.view.bounds.height, "the test needs a message taller than the screen")
        XCTAssertLessThanOrEqual(controller.card.frame.height, controller.view.bounds.height - 48 + 0.5)
        XCTAssertTrue(controller.view.bounds.contains(controller.card.frame))
        let scroll = try XCTUnwrap(surface.superview as? UIScrollView)
        XCTAssertTrue(scroll.isScrollEnabled)
        XCTAssertEqual(scroll.contentSize.height, surface.bounds.height, accuracy: 0.5)
    }

    // MARK: Ways out

    func testEveryWayOutClosesItOnceAndLeavesNothingBehind() throws {
        let ways: [(String, String, MsgDismissCause, (MsgOverlayHost) -> Void)] = [
            ("the close button", "dialog", .closeButton, { $0.controller?.closeButton?.fire() }),
            ("a tap outside", "bottom_sheet", .tapOutside, { $0.controller?.scrim.fire() }),
            ("the screen reader's escape", "full_screen", .back, { _ = $0.controller?.accessibilityPerformEscape() }),
            ("a swipe down", "bottom_sheet", .swipe, { host in
                host.dragged(CGPoint(x: 0, y: 40), velocity: .zero, state: .changed, vertical: true)
                host.dragged(CGPoint(x: 0, y: 400), velocity: CGPoint(x: 0, y: 100), state: .ended, vertical: true)
            }),
            ("a quick flick down", "bottom_sheet", .swipe, { $0.dragged(CGPoint(x: 0, y: 20), velocity: CGPoint(x: 0, y: 1_500), state: .ended, vertical: true) }),
            ("an edge swipe", "full_screen", .back, { $0.dragged(CGPoint(x: 600, y: 0), velocity: .zero, state: .ended, vertical: false) }),
            ("an action", "dialog", .action, { $0.dismiss(.action, animated: false) }),
        ]
        for (name, format, cause, leave) in ways {
            let stage = Stage(self)
            let causes = Locked<[MsgDismissCause]>([])
            weak var window: UIWindow?
            weak var controller: UIViewController?
            weak var surface: UIView?
            try autoreleasepool {
                let host = try present(stage, format: format, causes: causes)
                window = host.window
                controller = host.controller
                surface = host.controller?.surface
                wait(2, "the overlay to be up") { host.isPresenting }
                spin(0.05)
                leave(host)
                wait(3, "\(name) to close it") { !host.isPresenting }
                // Asking again changes nothing
                host.dismiss(.closeButton)
                host.dismiss(.hostGone, animated: false)
            }
            XCTAssertEqual(causes.value, [cause], name)
            XCTAssertFalse(stage.ambient.overlayIsOpen, name)
            wait(3, "\(name): the window to be released") { window == nil && controller == nil && surface == nil }
            XCTAssertFalse(stage.scene?.windows.contains { $0 is MsgOverlayWindow } ?? true, name)
            XCTAssertEqual(stage.reports.count, 0, name)
        }
    }

    func testWaysOutTheMessageDoesNotAllowDoNothing() throws {
        let stage = Stage(self)
        var content = stage.cardContent()
        content["dismiss"] = ["close_button": false, "tap_outside": false, "swipe": false]
        let causes = Locked<[MsgDismissCause]>([])
        let host = try present(stage, format: "bottom_sheet", content: content, causes: causes)
        let controller = try XCTUnwrap(host.controller)
        XCTAssertNil(controller.closeButton)
        XCTAssertNil(controller.handle)
        XCTAssertFalse(controller.card.gestureRecognizers?.contains { $0 is UIPanGestureRecognizer } ?? false)
        controller.scrim.fire()
        spin(0.1)
        XCTAssertTrue(host.isPresenting)
        XCTAssertEqual(causes.value, [])
        // The screen reader's escape always works
        XCTAssertTrue(controller.accessibilityPerformEscape())
        wait(3, "escape to close it") { !host.isPresenting }
        XCTAssertEqual(causes.value, [.back])
    }

    func testAShortDragSpringsBack() throws {
        let stage = Stage(self)
        let causes = Locked<[MsgDismissCause]>([])
        let host = try present(stage, format: "bottom_sheet", causes: causes)
        let controller = try XCTUnwrap(host.controller)
        wait(2, "the overlay to be up") { host.isPresenting }
        spin(0.05)
        host.dragged(CGPoint(x: 0, y: 30), velocity: .zero, state: .changed, vertical: true)
        XCTAssertEqual(controller.card.transform.ty, 30, accuracy: 0.01)
        XCTAssertLessThan(controller.scrim.alpha, 1)
        host.dragged(CGPoint(x: 0, y: -80), velocity: .zero, state: .changed, vertical: true)
        XCTAssertEqual(controller.card.transform.ty, 0, accuracy: 0.01, "a sheet can't be dragged upwards")
        host.dragged(CGPoint(x: 0, y: 30), velocity: CGPoint(x: 0, y: 50), state: .ended, vertical: true)
        wait(2, "the sheet to settle") { controller.card.transform == .identity && controller.scrim.alpha == 1 }
        XCTAssertTrue(host.isPresenting)
        XCTAssertEqual(causes.value, [])
        host.dragged(CGPoint(x: 0, y: 30), velocity: .zero, state: .cancelled, vertical: true)
        XCTAssertTrue(host.isPresenting)
    }

    func testAnimatedOpeningAndClosingEndInTheSameStates() throws {
        let stage = Stage(self)
        for format in ["bottom_sheet", "dialog", "full_screen"] {
            let causes = Locked<[MsgDismissCause]>([])
            let host = try present(stage, format: format, animated: true, causes: causes)
            let controller = try XCTUnwrap(host.controller)
            wait(3, "\(format) to open") { controller.card.transform == .identity && controller.card.alpha == 1 && controller.scrim.alpha == 1 }
            host.dismiss(.closeButton, animated: true)
            XCTAssertTrue(host.isPresenting, "still closing")
            wait(3, "\(format) to close") { !host.isPresenting }
            XCTAssertEqual(causes.value, [.closeButton], format)
        }
    }

    func testClosingWhileItIsStillOpeningIsSafe() throws {
        let stage = Stage(self)
        let causes = Locked<[MsgDismissCause]>([])
        let host = try present(stage, format: "bottom_sheet", animated: true, causes: causes)
        host.dismiss(.closeButton, animated: true)   // at once, in the middle of the opening animation
        host.dismiss(.tapOutside, animated: true)
        wait(3, "the overlay to close") { !host.isPresenting }
        XCTAssertEqual(causes.value, [.closeButton])
        XCTAssertNil(host.window)
    }

    // MARK: When it may show

    func testOnlyOneOverlayAtATime() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "dialog")
        XCTAssertFalse(host.canPresent)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(suffix: "2"), format: "dialog", width: host.contentWidth(for: .dialog)))
        let second = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        let called = Locked(false)
        XCTAssertFalse(host.present(MsgOverlayRequest(style: .dialog, message: stage.message, rules: MsgDismissRules(), surface: second,
                                                      onDismiss: { _ in called.value = true })))
        XCTAssertFalse(called.value)
        XCTAssertNil(second.superview)
    }

    func testNothingOpensWhileThePersonIsTyping() throws {
        let stage = Stage(self)
        let host = try host(stage)
        keyboard(UIResponder.keyboardWillChangeFrameNotification, height: 300)
        XCTAssertTrue(stage.ambient.keyboardIsShowing)
        XCTAssertFalse(host.canPresent)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "dialog", width: host.contentWidth(for: .dialog)))
        XCTAssertFalse(stage.runtime.present(prepared, near: stage.root.view) { _ in })
        XCTAssertNil(host.window)
        keyboard(UIResponder.keyboardWillHideNotification, height: 300)
        XCTAssertFalse(stage.ambient.keyboardIsShowing)
        XCTAssertTrue(host.canPresent)
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { _ in })
    }

    func testTheKeyboardPushesASheetUpAndLetsItDownAgain() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "bottom_sheet")
        let controller = try XCTUnwrap(host.controller)
        let resting = controller.card.frame.maxY
        keyboard(UIResponder.keyboardWillChangeFrameNotification, height: 250)
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.card.frame.maxY, resting - 250, accuracy: 1)
        XCTAssertGreaterThanOrEqual(controller.card.frame.minY, 0)
        keyboard(UIResponder.keyboardWillHideNotification, height: 250)
        controller.view.layoutIfNeeded()
        XCTAssertEqual(controller.card.frame.maxY, resting, accuracy: 1)
    }

    // MARK: Size changes

    func testADesignFrameMessageIsScaledWhenTheScreenChangesSize() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "dialog")
        let controller = try XCTUnwrap(host.controller)
        let surface = try XCTUnwrap(controller.surface)
        // Split view: the scene is narrower now
        try XCTUnwrap(host.window).frame.size.width = 300
        controller.view.frame.size.width = 300
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        XCTAssertEqual(surface.bounds.width, 300 - 48, accuracy: 0.5)
        XCTAssertTrue(controller.surface === surface, "the same views, scaled: nothing was laid out again")
        XCTAssertEqual(controller.card.frame.width, 300 - 48, accuracy: 0.5)
        XCTAssertEqual(controller.card.frame.midX, 150, accuracy: 0.5)
        XCTAssertTrue(host.isPresenting)
    }

    func testAMatchMyAppMessageIsLaidOutAgainForTheNewSize() throws {
        let stage = Stage(self)
        stage.services.setStyles(ReferenceStyles())
        let host = try host(stage)
        let content = stage.cardContent(mode: "match_app")
        let prepared = try XCTUnwrap(stage.prepare(self, content, format: "dialog", width: host.contentWidth(for: .dialog)))
        let asked = Locked<[CGFloat]>([])
        let causes = Locked<[MsgDismissCause]>([])
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view, relayout: { width, done in
            asked.value.append(width)
            guard let request = try? stage.request(content, format: "dialog", width: width) else { return done(nil) }
            stage.runtime.prepare(request, completion: done)
        }, onDismiss: { causes.value.append($0) }))
        let controller = try XCTUnwrap(host.controller)
        controller.view.layoutIfNeeded()
        let first = try XCTUnwrap(controller.surface)
        try XCTUnwrap(host.window).frame.size.width = 320
        controller.view.frame.size.width = 320
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        controller.view.layoutIfNeeded()   // laying out twice asks only once
        wait(5, "the new layout") { controller.surface !== first }
        XCTAssertEqual(asked.value, [272])
        XCTAssertEqual(controller.surface?.bounds.width ?? 0, 272, accuracy: 0.5)
        XCTAssertNil(first.superview)
        XCTAssertTrue(host.isPresenting)
        XCTAssertEqual(causes.value, [])
    }

    func testAMessageThatCannotBeLaidOutAgainCloses() throws {
        let stage = Stage(self)
        stage.services.setStyles(ReferenceStyles())
        let host = try host(stage)
        let content = stage.cardContent(mode: "match_app")
        let prepared = try XCTUnwrap(stage.prepare(self, content, format: "dialog", width: host.contentWidth(for: .dialog)))
        let causes = Locked<[MsgDismissCause]>([])
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view, relayout: { _, done in
            MsgMain.async { done(nil) }
        }, onDismiss: { causes.value.append($0) }))
        let controller = try XCTUnwrap(host.controller)
        controller.view.layoutIfNeeded()
        controller.view.frame.size.width = 320
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        wait(3, "the overlay to close") { !host.isPresenting }
        XCTAssertEqual(causes.value, [.failure])
    }

    // MARK: The scene, the gate, and failures

    func testWhenTheSceneGoesAwayTheOverlayGoesWithIt() throws {
        let stage = Stage(self)
        let causes = Locked<[MsgDismissCause]>([])
        let host = try present(stage, format: "full_screen", causes: causes)
        #if targetEnvironment(macCatalyst)
        host.sceneDisconnected()   // posting the notification by hand upsets AppKit's own scene bookkeeping
        #else
        NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: stage.scene)
        #endif
        XCTAssertFalse(host.isPresenting)
        XCTAssertEqual(causes.value, [.hostGone])
        XCTAssertNil(host.window)
        XCTAssertFalse(stage.ambient.overlayIsOpen)
    }

    func testSwitchingMessagesOffClosesTheOverlayAtOnce() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "dialog", width: 300))
        let causes = Locked<[MsgDismissCause]>([])
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { causes.value.append($0) })
        let host = try host(stage)
        XCTAssertTrue(host.isPresenting)
        stage.services.gate.setEnabledInApp(false)
        wait(2, "the overlay to close") { !host.isPresenting }
        XCTAssertEqual(causes.value, [.hostGone])
        XCTAssertFalse(stage.runtime.present(prepared, near: stage.root.view) { _ in }, "and nothing opens while off")
    }

    func testAFailureWhilePresentingShowsNothingAndLeavesNoWindow() throws {
        let stage = Stage(self)
        let host = try host(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "dialog", width: host.contentWidth(for: .dialog)))
        for site in [MsgSite.overlayPresent, .surfaceBuild, .componentMake] {
            MsgFault.arm(site, .error(nil), times: 1)
            let called = Locked(false)
            XCTAssertFalse(stage.runtime.present(prepared, near: stage.root.view) { _ in called.value = true }, site.rawValue)
            XCTAssertFalse(host.isPresenting, site.rawValue)
            XCTAssertNil(host.window, site.rawValue)
            XCTAssertFalse(stage.ambient.overlayIsOpen, site.rawValue)
            XCTAssertFalse(called.value, site.rawValue)
            MsgFault.disarmAll()
        }
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { _ in })
    }

    func testInlineFormatsAreNotOverlays() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "inline_card", width: 300))
        XCTAssertFalse(stage.runtime.present(prepared, near: stage.root.view) { _ in })
        XCTAssertNil(MsgOverlayStyle(.inlineCarousel))
    }

    func testWhatWasDrawnIsReportedWithTheChrome() throws {
        let stage = Stage(self)
        let host = try present(stage, format: "bottom_sheet")
        let boxes = host.reportedBoxes()
        XCTAssertEqual(Array(boxes.map { $0.id }.prefix(2)), ["root", "pic"])
        let close = try XCTUnwrap(boxes.first { $0.id == "$close" })
        XCTAssertEqual(close.type, "chrome")
        XCTAssertEqual(close.w, 32, accuracy: 0.01)
        XCTAssertNotNil(boxes.first { $0.id == "$handle" })
        let root = try XCTUnwrap(boxes.first { $0.id == "root" })
        let card = try XCTUnwrap(host.controller).card
        let frame = card.convert(card.bounds, to: nil)
        XCTAssertEqual(root.x, Double(frame.minX), accuracy: 0.5)
        XCTAssertEqual(root.y, Double(frame.minY), accuracy: 0.5)
        // The close button sits 8 points down and 12 in from the card's trailing edge
        XCTAssertEqual(close.x, Double(frame.maxX) - 12 - 32, accuracy: 0.5)
        XCTAssertEqual(close.y, Double(frame.minY) + 8, accuracy: 0.5)
        host.dismiss(.closeButton, animated: false)
        XCTAssertEqual(host.reportedBoxes().count, 0)
    }

    func testTheAppStaysInChargeOfRotationAndTheStatusBar() throws {
        final class AppScreen: UIViewController {
            override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }
            override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
            override var prefersStatusBarHidden: Bool { true }
            override var prefersHomeIndicatorAutoHidden: Bool { true }
        }
        let stage = Stage(self)
        let app = AppScreen()
        stage.window.rootViewController = app
        app.view.addSubview(stage.root.view)
        let host = try present(stage, format: "full_screen")
        let controller = try XCTUnwrap(host.controller)
        XCTAssertEqual(controller.supportedInterfaceOrientations, .portrait)
        XCTAssertEqual(controller.preferredStatusBarStyle, .lightContent)
        XCTAssertTrue(controller.prefersStatusBarHidden)
        XCTAssertTrue(controller.prefersHomeIndicatorAutoHidden)
    }
}
