import UIKit
import XCTest
@testable import ClikgateMessages

/// The phone's text size and light and dark: a message follows them while it is on screen, drawn again in the
/// same showing, which counts nothing more.
@MainActor
final class AppearanceTests: XCTestCase {
    private struct Rig {
        let stage: Stage
        let presenter: MsgPresenter
        let place: MsgPlaceView
        let slot: MsgSlot
        /// The screen the place is in; the test sets its traits.
        let screen: UIViewController
    }

    private func rig(_ messages: [[String: Any]], cap: Double = 1.3, start: Bool = true) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        let settings: [String: Any] = ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en",
                                       "text_scale_cap": cap]
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: ["settings": settings])))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let screen = UIViewController()
        stage.root.addChild(screen)
        screen.view.frame = stage.root.view.bounds
        stage.root.view.addSubview(screen.view)
        screen.didMove(toParent: stage.root)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        screen.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        if start {
            presenter.start()
            presenter.register(slot)
        }
        return Rig(stage: stage, presenter: presenter, place: place, slot: slot, screen: screen)
    }

    private func events(_ rig: Rig, _ type: String) -> [[String: Any]] {
        rig.presenter.events.waiting.filter { $0["type"] as? String == type }
    }

    private func headingSize(_ view: UIView?) -> Double {
        guard let view = view else { return 0 }
        if let box = view as? MsgBoxView, box.box.kind == .heading { return box.box.fontSize ?? 0 }
        for child in view.subviews {
            let size = headingSize(child)
            if size > 0 { return size }
        }
        return 0
    }

    /// A card with a heading and a button; on the design frame it has a dark design of its own.
    private func content(_ mode: String) -> [String: Any] {
        var content: [String: Any] = ["schema_version": 1, "design_mode": mode, "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
            ["id": "go", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/wallet/fund"]],
        ]]]
        if mode == "custom" {
            content["dark"] = ["mode": "custom", "root": ["id": "droot", "type": "container", "style": ["background": "#000000"], "children": [
                ["id": "dh", "type": "heading", "text": "t_title", "style": ["color": "#FFFFFF"]],
            ]]]
        }
        return content
    }

    private func largeText(_ rig: Rig) {
        rig.stage.root.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge), forChild: rig.screen)
    }

    func testMatchMyAppFollowsTheTextSizeWholeAndIsDrawnAgainWhenItChangesInTheSameShowing() throws {
        let id = TestIds.make("iam_", "C")
        let rig = rig([TestManifest.card(id, content: content("match_app"))])
        wait(5, "the card", until: { rig.place.content != nil })
        let first = rig.place.content
        let normal = headingSize(first)
        XCTAssertGreaterThan(normal, 0)
        largeText(rig)
        wait(5, "drawn again at the new size", until: { rig.place.content != nil && rig.place.content !== first })
        // As large as the phone's setting up to 2.0, past the organisation's cap (a Mac keeps its text size whatever the
        // setting)
        let scale = min(2, max(1, MsgRuntime.textScale(rig.place.traitCollection)))
        XCTAssertEqual(headingSize(rig.place.content), normal * scale, accuracy: 0.01)
        wait(4, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1, "the same showing")
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
    }

    func testADesignOnTheFrameIsDrawnAgainUpToTheOrganisationsCap() throws {
        let rig = rig([TestManifest.card(content: content("custom"))])
        wait(5, "the card", until: { rig.place.content != nil })
        let first = rig.place.content
        let normal = headingSize(first)
        largeText(rig)
        wait(5, "drawn again at the new size", until: { rig.place.content != nil && rig.place.content !== first })
        XCTAssertEqual(headingSize(rig.place.content), normal * min(1.3, max(1, MsgRuntime.textScale(rig.place.traitCollection))), accuracy: 0.01)
    }

    func testAMessageIsPreparedWithThePhonesWholeTextSizeAndTheCapForTheDesignFrame() throws {
        let rig = rig([TestManifest.card(content: content("match_app"))], cap: 1.15, start: false)
        let prepared = Locked<MsgPrepared?>(nil)
        let slot = MsgSlot(key: "home_top")
        slot.guessWidth = 358
        slot.deliver = { prepared.value = $0 }
        rig.presenter.start()
        rig.presenter.register(slot)
        wait(5, "the message", until: { prepared.value != nil })
        let env = try XCTUnwrap(prepared.value?.env)
        // The layout caps the text on the design frame only (each slide on its own); everything else follows the setting
        XCTAssertEqual(env.textScaleCap, 1.15)
        XCTAssertEqual(env.textScale, MsgRuntime.textScale(UIScreen.main.traitCollection))
        rig.presenter.unregister(slot)
    }

    func testAPlaceIsDrawnAgainInDarkModeAndBackInTheSameShowing() throws {
        let id = TestIds.make("iam_", "C")
        let rig = rig([TestManifest.card(id, content: content("custom"))])
        wait(5, "the card", until: { rig.place.content != nil })
        XCTAssertEqual((rig.place.content as? MsgSurfaceView)?.surface.rootId, "root")
        rig.screen.overrideUserInterfaceStyle = .dark
        wait(5, "the dark design", until: { (rig.place.content as? MsgSurfaceView)?.surface.rootId == "droot" })
        rig.screen.overrideUserInterfaceStyle = .light
        wait(5, "the light design", until: { (rig.place.content as? MsgSurfaceView)?.surface.rootId == "root" })
        wait(4, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
    }

    func testAPopUpIsDrawnAgainInDarkModeAndWithALargerTextSizeInTheSameShowing() throws {
        let id = TestIds.make("iam_", "O")
        var dialog = TestManifest.overlay(id, format: "dialog")
        dialog["content"] = content("custom")
        let rig = rig([dialog])
        rig.presenter.setScreen("home")
        wait(5, "the dialog", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        let controller = try XCTUnwrap(host.controller)
        let card = controller.card
        XCTAssertEqual(controller.surface?.surface.rootId, "root")
        host.window?.overrideUserInterfaceStyle = .dark
        wait(5, "the dark design", until: { controller.surface?.surface.rootId == "droot" })
        // A larger text size reaches the pop-up the same way (its window takes the phone's own)
        host.window?.overrideUserInterfaceStyle = .light
        wait(5, "the light design", until: { controller.surface?.surface.rootId == "root" })
        let before = controller.surface
        let normal = headingSize(before)
        controller.traitCollectionDidChange(UITraitCollection(traitsFrom: [controller.traitCollection,
                                                                           UITraitCollection(preferredContentSizeCategory: .extraSmall)]))
        wait(5, "drawn again", until: { controller.surface != nil && controller.surface !== before })
        XCTAssertEqual(headingSize(controller.surface), normal, accuracy: 0.01, "drawn with the size it has now")
        XCTAssertTrue(host.controller === controller && controller.card === card, "the same pop-up")
        wait(4, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty)
        host.dismiss(.closeButton, animated: false)
    }
}
