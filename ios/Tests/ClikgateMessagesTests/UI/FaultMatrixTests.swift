import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Fault injection at every guarded step, one step at a time, through the whole life of messages: a message's
/// signature is checked, an image stored, a layout parsed and its actions checked, a card shown in a place and tapped, a carousel
/// swiped, an overlay opened and resized. Whatever is injected (an error, broken data, a slow phone), the app keeps
/// running, nothing half-drawn stays on screen, and nothing unchecked is ever run.
///
/// The test walks `MsgSite.all` and fails for any step the walk never reached, so a new guarded step can't be
/// added without being proven here.
@MainActor
final class FaultMatrixTests: XCTestCase {
    private final class Performer: MsgActionPerforming {
        var count = 0
        func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { count += 1 }
    }

    private struct Outcome {
        var messageAccepted = false
        var imageStored = false
        var parsed = false
        var cardShown = false
        var actionsRun = 0
        var carouselShown = false
        var carouselAlive = false
        var overlayOpened = false
        var overlayResized = false
        var greeting = ""
        var storyOpened = false
        var storyMoved = false
    }

    /// Everything a message module does, once. Each step carries on when an earlier one failed.
    private func walk(_ stage: Stage) throws -> Outcome {
        var outcome = Outcome()
        let performer = Performer()
        stage.runtime.performer = performer
        stage.services.setStyles(ReferenceStyles())

        // A manifest arrives, and the signature of each message in it is checked before anything of the message is used
        outcome.messageAccepted = (try? TestManifest.parsed([TestManifest.card()]))?.entries.count == 1

        // Its image is downloaded and stored; a later session reads it back
        let picture = TestImages.data(width: 600, height: 300)
        let ref = try XCTUnwrap(MsgAssetRef(sha256: MsgDigest.sha256Hex(picture), bytes: picture.count))
        outcome.imageStored = stage.services.store.store(picture, as: ref) == .stored

        // Its layout is parsed and every action checked before the message may ever show
        let content = stage.cardContent()
        let layout = stage.services.guardian.run(.parse, stage.message) { try MsgLayoutParser.parse(content, format: "inline_card") }
        if let layout = layout {
            let safe = stage.services.guardian.run(.actionCheck, stage.message) {
                try layout.actions.map { try MsgActionSafety.check($0, policy: stage.runtime.actionPolicy, values: nil) }
            }
            outcome.parsed = safe != nil
        }

        // An inline card in its place, and a tap on each of its buttons
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        stage.root.view.addSubview(place)
        if outcome.parsed, outcome.imageStored, let layout = layout {
            var env = MsgLayoutEnvironment(width: 358)
            env.texts = stage.texts
            let request = MsgPrepareRequest(message: stage.message, layout: layout, env: env, assets: [stage.image: ref], screenScale: 2)
            if let prepared = prepare(stage, request) {
                outcome.cardShown = stage.runtime.show(prepared, in: place, animated: false)
                let surface = place.content as? MsgSurfaceView
                let buttons = surface?.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.filter { $0.box.kind == .button } ?? []
                buttons.forEach { $0.fire() }
                outcome.actionsRun = performer.count
            }
        }

        // A carousel, swiped to its last slide
        let row = MsgPlaceView(frame: CGRect(x: 16, y: 480, width: 358, height: 0))
        stage.root.view.addSubview(row)
        if outcome.imageStored, let carouselLayout = try? MsgLayoutParser.parse(stage.carouselContent(slides: 5), format: "inline_carousel") {
            var env = MsgLayoutEnvironment(width: 358)
            env.texts = stage.texts
            let request = MsgPrepareRequest(message: stage.message, layout: carouselLayout, env: env, assets: [stage.image: ref], screenScale: 2)
            if let prepared = prepare(stage, request), stage.runtime.show(prepared, in: row, animated: false) {
                outcome.carouselShown = true
                row.frame.size.height = row.currentHeight
                row.layoutIfNeeded()
                if let carousel = row.content as? MsgCarouselView {
                    carousel.layoutIfNeeded()
                    carousel.go(to: 4, animated: false)
                    outcome.carouselAlive = !row.isEmpty && carousel.livePageCount > 0
                }
            }
        }

        // The app's own values go into a message's words just before it is drawn
        var local = MsgLocalNames()
        local.names = ["first_name"]
        stage.services.locals.set(declared: ["first_name"])
        stage.services.locals.set(source: { _, answer in answer(["first_name": "Ada"]) })
        let greeting = Locked("")
        stage.services.locals.fill(["t": "Hi {{first_name|there}}"], local, guardian: stage.services.guardian, message: stage.message) { texts, _ in
            greeting.value = texts["t"] ?? ""
        }
        outcome.greeting = greeting.value

        // A story of two parts: opened, moved on to its second part, closed
        let stories = stage.runtime.stories
        let parts = (0..<2).map { index in
            MsgStoryPart(id: "p\(index)") { width, pictures, done in
                guard let request = try? stage.request(stage.cardContent(picture: false, suffix: "s\(index)"), format: "full_screen", width: width) else { return done(nil) }
                request.decodes = pictures
                stage.runtime.prepare(request, completion: done)
            }
        }
        let play = MsgStoryRequest(stories: [MsgStory(ref: stage.message, parts: parts)])
        play.near = stage.root.view
        let storyGone = Locked(false)
        play.onClosed = { _ in storyGone.value = true }
        if stories.open(play) {
            var end = Date().addingTimeInterval(5)
            while !stories.isOpen, !storyGone.value, Date() < end { spin(0.01) }
            outcome.storyOpened = stories.isOpen
            stories.next()
            end = Date().addingTimeInterval(5)
            while stories.isOpen, stories.position?.part != 1, Date() < end { spin(0.01) }
            outcome.storyMoved = stories.position?.part == 1
            XCTAssertEqual(stories.isOpen, stories.window != nil)
            stories.dismiss(MsgStoryEnd.gone, animated: false)
        }
        XCTAssertFalse(stories.isBusy)
        XCTAssertNil(stories.window, "a story is whole or gone")

        // A dialog in Match my app, then the scene gets narrower and it is laid out again
        let dialog = stage.cardContent(mode: "match_app", picture: false, suffix: "d")
        if let host = stage.runtime.overlayHost(near: stage.root.view),
           let request = try? stage.request(dialog, format: "dialog", width: host.contentWidth(for: .dialog)),
           let prepared = prepare(stage, request) {
            outcome.overlayOpened = stage.runtime.present(prepared, near: stage.root.view, relayout: { width, done in
                guard let again = try? stage.request(dialog, format: "dialog", width: width) else { return done(nil) }
                stage.runtime.prepare(again, completion: done)
            }, onDismiss: { _ in })
            if outcome.overlayOpened, let controller = host.controller, let first = controller.surface {
                controller.view.frame.size.width = 320
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                let end = Date().addingTimeInterval(3)
                while host.isPresenting, controller.surface === first, Date() < end { spin(0.01) }
                outcome.overlayResized = host.isPresenting && controller.surface !== first
            }
        }
        return outcome
    }

    private func prepare(_ stage: Stage, _ request: MsgPrepareRequest) -> MsgPrepared? {
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        return result.value
    }

    func testWithoutAnyFaultTheWholeWalkSucceeds() throws {
        let stage = Stage(self)
        let outcome = try walk(stage)
        XCTAssertTrue(outcome.messageAccepted && outcome.imageStored && outcome.parsed && outcome.cardShown)
        XCTAssertEqual(outcome.actionsRun, 2)
        XCTAssertTrue(outcome.carouselShown && outcome.carouselAlive && outcome.overlayOpened && outcome.overlayResized)
        XCTAssertTrue(outcome.storyOpened && outcome.storyMoved)
        XCTAssertEqual(outcome.greeting, "Hi \u{2068}Ada\u{2069}")
        XCTAssertEqual(stage.reports.count, 0)
        // The walk reaches every guarded step there is
        for site in MsgSite.all {
            XCTAssertGreaterThan(MsgFault.hitCount(site), 0, "\(site.rawValue) is never reached by the walk: add it")
        }
    }

    func testAnErrorAtAnyStepIsContained() throws {
        for site in MsgSite.all {
            let stage = Stage(self)
            MsgFault.arm(site, .error(nil))
            let outcome = try walk(stage)
            XCTAssertGreaterThan(MsgFault.hitCount(site), 0, site.rawValue)
            MsgFault.disarmAll()

            // What must not have happened, step by step
            switch site {
            case .signature: XCTAssertFalse(outcome.messageAccepted, "a message whose signature couldn't be checked is never used")
            case .assetWrite: XCTAssertFalse(outcome.imageStored || outcome.cardShown || outcome.carouselShown, site.rawValue)
            case .parse, .actionCheck: XCTAssertFalse(outcome.cardShown, site.rawValue)
            case .assetRead, .imageDecode, .surfaceBuild, .componentMake, .placeAttach:
                XCTAssertFalse(outcome.cardShown || outcome.carouselShown, site.rawValue)
            case .style, .textMeasure, .layout:
                XCTAssertFalse(outcome.cardShown || outcome.carouselShown || outcome.overlayOpened, site.rawValue)
            case .actionRun: XCTAssertEqual(outcome.actionsRun, 0, "an action that couldn't be checked is never run")
            case .carouselPage: XCTAssertFalse(outcome.carouselShown || outcome.carouselAlive, "a carousel whose slides can't be built never appears")
            case .overlayPresent: XCTAssertFalse(outcome.overlayOpened, site.rawValue)
            case .overlayLayout: XCTAssertFalse(outcome.overlayResized, site.rawValue)
            case .localValues: XCTAssertEqual(outcome.greeting, "Hi there", "the app couldn't be asked: the words it has without the app")
            case .storyOpen, .storyPart: XCTAssertFalse(outcome.storyOpened || outcome.storyMoved, site.rawValue)
            default: break
            }
            if site == .actionCheck { XCTAssertEqual(outcome.actionsRun, 0, "nothing runs unchecked") }
            // Whatever failed, nothing half-drawn is left: a place is whole or empty, an overlay is open or gone
            for place in stage.root.view.subviews.compactMap({ $0 as? MsgPlaceView }) {
                XCTAssertEqual(place.isEmpty, place.isHidden, site.rawValue)
                XCTAssertEqual(place.isEmpty, place.currentHeight == 0, site.rawValue)
                XCTAssertEqual(place.subviews.count, place.isEmpty ? 0 : 1, site.rawValue)
            }
            let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
            XCTAssertEqual(host.isPresenting, host.window != nil, site.rawValue)
            XCTAssertEqual(stage.ambient.overlayIsOpen, host.isPresenting, site.rawValue)
            if site != .signature, site != .assetWrite {
                XCTAssertGreaterThan(stage.reports.count, 0, "\(site.rawValue): the failure is reported")
                XCTAssertTrue(stage.reports.reasons.allSatisfy { $0 == .faultInjected || $0 == .circuitOpen || $0 == .renderFailed }, "\(site.rawValue): \(stage.reports.reasons)")
            }
        }
    }

    func testACarouselWhoseWrappedNeighbourCannotBeBuiltIsTakenOutWhole() throws {
        let stage = Stage(self)
        let content = stage.carouselContent(slides: 4, settings: ["slide_size": "centered_peek", "slide_corner_radius": 12])
        let prepared = try XCTUnwrap(stage.prepare(self, content, format: "inline_carousel", width: 358))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false), "the first slide is built")
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        // Laid out, the first slide needs the last one beside it (looping) and the next one: they fail
        MsgFault.arm(.carouselPage, .error(nil))
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        MsgFault.disarmAll()
        XCTAssertTrue(carousel.isHidden, "nothing of it is seen any more")
        XCTAssertEqual(carousel.livePageCount, 0)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        XCTAssertEqual(stage.reports.reasons, [.faultInjected])
        wait(2, "the place to collapse") { place.isEmpty }
    }

    func testBrokenDataAtAnyStepIsContained() throws {
        for site in MsgSite.all {
            let stage = Stage(self)
            MsgFault.arm(site, .corrupt)
            _ = try walk(stage)
            MsgFault.disarmAll()
            for place in stage.root.view.subviews.compactMap({ $0 as? MsgPlaceView }) {
                XCTAssertEqual(place.isEmpty, place.isHidden, site.rawValue)
                XCTAssertEqual(place.subviews.count, place.isEmpty ? 0 : 1, site.rawValue)
            }
            XCTAssertFalse(stage.reports.reasons.contains(.internalError), "\(site.rawValue): broken data is named, not a surprise")
        }
    }

    func testASlowPhoneAtAnyStepStillShowsEverything() throws {
        for site in MsgSite.all {
            let stage = Stage(self)
            MsgFault.arm(site, .delay(seconds: 0.002))
            let outcome = try walk(stage)
            MsgFault.disarmAll()
            XCTAssertTrue(outcome.cardShown && outcome.carouselAlive && outcome.overlayOpened && outcome.overlayResized, site.rawValue)
            XCTAssertTrue(outcome.storyOpened && outcome.storyMoved, site.rawValue)
            XCTAssertEqual(outcome.actionsRun, 2, site.rawValue)
            XCTAssertEqual(stage.reports.count, 0, site.rawValue)
        }
    }
}
