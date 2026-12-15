import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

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

    func testTheDotsUnderACarouselAreDrawnInTheThemesColoursForLightAndForDark() throws {
        let slides: [[String: Any]] = (0..<3).map { index in
            ["id": "s\(index)", "design_mode": "match_app", "root": ["id": "r\(index)", "type": "container",
                                                                      "children": [["id": "h\(index)", "type": "heading", "text": "t_title"]]]]
        }
        let message = TestManifest.card(TestIds.make("iam_", "K"), format: "inline_carousel",
                                        content: ["schema_version": 1, "slides": slides, "carousel": ["movement": "swipe", "indicator": "dots"]])
        let rig = rig([message])
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        /// The dots as they are drawn now: the view, and the colours of the first dot (the slide on screen) and
        /// of the second.
        func dots() throws -> (view: MsgCarouselIndicator, current: [Int], other: [Int]) {
            let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
            carousel.layoutIfNeeded()
            let view = try XCTUnwrap(carousel.subviews.compactMap { $0 as? MsgCarouselIndicator }.first { !$0.isAccessibilityElement })
            let marks = view.marksFrame, picture = view.bitmap()
            func colour(_ x: CGFloat) -> [Int] {
                let found = pixel(picture, x: Int(x), y: Int(marks.midY))
                return [Int(found.r), Int(found.g), Int(found.b), Int(found.a)]
            }
            return (view, colour(marks.minX + 4), colour(marks.minX + 18))
        }
        /// What a dot of `token` looks like in the picture (`alpha` of 255: as it is drawn over nothing).
        func expected(_ token: String, dark: Bool, alpha: Int = 255) -> [Int] {
            let colour = rig.presenter.theme.color(token, isDark: dark)
            return [Int(colour.red) * alpha / 255, Int(colour.green) * alpha / 255, Int(colour.blue) * alpha / 255, alpha]
        }
        /// The colour found is the theme's `token` for `dark` and not its colour for the other appearance: told apart
        /// by which of the two it is nearer to, because a display's colour matching moves every colour a little.
        func check(_ found: [Int], _ token: String, dark: Bool, alpha: Int = 255, _ what: String, line: UInt = #line) {
            func distance(_ other: [Int]) -> Int { (0..<3).reduce(0) { $0 + abs(found[$1] - other[$1]) } }
            let own = distance(expected(token, dark: dark, alpha: alpha)), other = distance(expected(token, dark: !dark, alpha: alpha))
            XCTAssertLessThan(own, other, "\(what): \(found)", line: line)
            XCTAssertLessThan(own, 60, "\(what): \(found) for \(expected(token, dark: dark, alpha: alpha))", line: line)
            XCTAssertEqual(Double(found[3]), Double(alpha), accuracy: 6, "\(what): how see-through it is", line: line)
        }
        XCTAssertNotEqual(expected("primary", dark: false), expected("primary", dark: true), "the theme has a colour for each")
        let light = try dots()
        check(light.current, "primary", dark: false, "the current slide's dot")
        check(light.other, "muted", dark: false, alpha: 110, "another slide's dot")
        // Dark mode: the carousel is drawn again, its dots in the theme's dark colours
        rig.screen.overrideUserInterfaceStyle = .dark
        wait(5, "drawn again", until: { (try? dots().view).map { $0 !== light.view } == true })
        let dark = try dots()
        check(dark.current, "primary", dark: true, "the current slide's dot in dark mode")
        check(dark.other, "muted", dark: true, alpha: 110, "another slide's dot in dark mode")
        // And back
        rig.screen.overrideUserInterfaceStyle = .light
        wait(5, "drawn again", until: { (try? dots().view).map { $0 !== dark.view } == true })
        check(try dots().current, "primary", dark: false, "the current slide's dot in light mode again")
    }

    func testAPopUpKeepsTheAppsOwnLightOrDarkWhenItIsDrawnAgain() throws {
        var dialog = TestManifest.overlay(TestIds.make("iam_", "O"), format: "dialog")
        dialog["content"] = content("custom")
        // An app that sets light or dark for itself: here, the other one than the phone's
        let rig = rig([dialog], start: false)
        let phone = rig.stage.window.traitCollection.userInterfaceStyle
        let own: UIUserInterfaceStyle = phone == .dark ? .light : .dark
        let design = own == .dark ? "droot" : "root"
        rig.screen.overrideUserInterfaceStyle = own
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(6, "the dialog", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        let controller = try XCTUnwrap(host.controller)
        XCTAssertEqual(controller.surface?.surface.rootId, design, "drawn as the app is")
        // The pop-up is in a window of its own, which the app's setting doesn't reach: it is given the app's
        XCTAssertEqual(host.window?.traitCollection.userInterfaceStyle, own)
        spin(0.8)
        XCTAssertEqual(controller.surface?.surface.rootId, design)
        // Drawn again (a rotation, another text size): still as the app is
        let before = controller.surface
        host.containerLaidOut(width: controller.view.bounds.width, again: true)
        wait(5, "drawn again", until: { controller.surface != nil && controller.surface !== before })
        XCTAssertEqual(controller.surface?.surface.rootId, design)
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty)
        host.dismiss(.closeButton, animated: false)
        rig.presenter.runtime.hideAll()

        // An app that follows the phone: its pop-up's window is left to follow it too
        let other = self.rig([dialog])
        wait(6, "the dialog", until: { other.presenter.isOverlayShowing })
        let window = try XCTUnwrap(other.stage.runtime.overlayHost(near: other.place)?.window)
        XCTAssertEqual(window.overrideUserInterfaceStyle, .unspecified)
        XCTAssertEqual(window.traitCollection.userInterfaceStyle, other.stage.window.traitCollection.userInterfaceStyle)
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
