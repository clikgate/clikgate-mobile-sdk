import UIKit
import XCTest
@testable import ClikgateMessages

/// The failures a guard can't catch: a frozen screen, memory that only grows, views that outlive their screen.
/// Each test drives the real path (prepare in the background, build on the main thread, show, take down) many
/// times and checks three things: nothing held the main thread for 100 ms, nothing is left alive, and nothing was
/// reported as failed.
@MainActor
final class StressTests: XCTestCase {
    private func assertNoFreeze(_ stage: Stage, _ monitor: StallMonitor, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        monitor.stop()
        let own = stage.services.guardian.longestMainThreadMilliseconds
        print("STALL \(what): longest piece of message work on the main thread \(String(format: "%.1f", own)) ms; longest main-thread stall \(String(format: "%.1f", monitor.longestMilliseconds)) ms")
        XCTAssertLessThan(own, MsgLimits.mainThreadMilliseconds, "\(what): message work held the main thread", file: file, line: line)
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, "\(what): the main thread was blocked", file: file, line: line)
    }

    func testOpeningAndClosingOverlaysAHundredTimesLeaksNothing() throws {
        let stage = Stage(self)
        let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
        stage.storeImage()
        // The first message warms the fonts and the image code, as the app's own first screen would have
        _ = try stage.prepare(self, stage.cardContent(), format: "dialog", width: host.contentWidth(for: .dialog))
        stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        var windows = NSHashTable<UIWindow>.weakObjects(), surfaces = NSHashTable<UIView>.weakObjects()
        let closed = Locked(0)
        let formats = ["bottom_sheet", "dialog", "full_screen"]
        for round in 0..<100 {
            try autoreleasepool {
                let format = formats[round % 3]
                let style = try XCTUnwrap(MsgOverlayStyle(XCTUnwrap(MsgFormat(name: format))))
                let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: format, width: host.contentWidth(for: style)))
                XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { _ in closed.value += 1 }, "round \(round)")
                windows.add(host.window)
                surfaces.add(host.controller?.surface)
                if round % 4 == 0 { spin(0.03) }   // sometimes mid-animation, sometimes settled
                host.dismiss(round % 2 == 0 ? .closeButton : .tapOutside, animated: round % 5 != 0)
                wait(3, "round \(round) to close") { !host.isPresenting }
            }
        }
        XCTAssertEqual(closed.value, 100)
        assertNoFreeze(stage, monitor, "100 overlays")
        stage.services.decoder.dropRecent()
        wait(5, "every overlay window and surface to be released") { windows.allObjects.isEmpty && surfaces.allObjects.isEmpty }
        wait(5, "every decoded picture to be released") { stage.services.budget.usedBytes == 0 }
        XCTAssertFalse(stage.ambient.overlayIsOpen)
        XCTAssertEqual(stage.reports.count, 0)
        XCTAssertFalse(stage.services.breaker.isOpen)
        windows = .weakObjects(); surfaces = .weakObjects()
    }

    func testShowingAndClearingAPlaceTwoHundredTimesLeaksNothing() throws {
        let stage = Stage(self)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        stage.storeImage()
        let card = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 358))
        let carousel = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: 6), format: "inline_carousel", width: 358))
        stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        let shown = NSHashTable<UIView>.weakObjects()
        for round in 0..<200 {
            autoreleasepool {
                XCTAssertTrue(stage.runtime.show(round % 2 == 0 ? card : carousel, in: place, animated: round % 7 == 0), "round \(round)")
                shown.add(place.content)
                if let pager = place.content as? MsgCarouselView {
                    place.frame.size.height = place.currentHeight
                    place.layoutIfNeeded()
                    pager.layoutIfNeeded()
                    for page in [3, 5, 1] { pager.go(to: page, animated: false) }
                }
                if round % 10 == 0 { spin(0.01) }
                place.clear(animated: round % 9 == 0)
            }
        }
        wait(5, "the place to be empty") { place.isEmpty && place.subviews.isEmpty }
        assertNoFreeze(stage, monitor, "200 inline messages")
        XCTAssertEqual(place.currentHeight, 0)
        wait(5, "every message's views to be released") { shown.allObjects.isEmpty }
        XCTAssertEqual(stage.reports.count, 0)
        // The prepared messages still hold their pictures; letting go of them gives the memory back
        XCTAssertGreaterThan(stage.services.budget.usedBytes, 0)
    }

    func testPreparingManyMessagesInTheBackgroundKeepsTheMainThreadFree() throws {
        let stage = Stage(self)
        stage.storeImage()
        _ = try stage.prepare(self, stage.cardContent(), width: 358)
        stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        let finished = Locked(0)
        // Forty messages at once, each with a picture to decode and text to lay out
        for index in 0..<40 {
            let request = try stage.request(stage.cardContent(suffix: "\(index)"), format: "inline_card", width: CGFloat(300 + index))
            stage.runtime.prepare(request) { prepared in
                XCTAssertNotNil(prepared)
                finished.value += 1
            }
        }
        wait(30, "every message to be prepared") { finished.value == 40 }
        assertNoFreeze(stage, monitor, "40 messages prepared at once")
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testTurningThePhoneOverAndOverNeverBreaksAnOverlayOrAPlace() throws {
        let stage = Stage(self)
        let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 100, width: 390, height: 0))
        stage.root.view.addSubview(place)
        let inline = try XCTUnwrap(stage.prepare(self, stage.cardContent(suffix: "i"), width: 390))
        XCTAssertTrue(stage.runtime.show(inline, in: place, animated: false))
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "bottom_sheet", width: host.contentWidth(for: .sheet)))
        let causes = Locked<[MsgDismissCause]>([])
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { causes.value.append($0) })
        let controller = try XCTUnwrap(host.controller), window = try XCTUnwrap(host.window)
        stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        let sizes = [CGSize(width: 844, height: 390), CGSize(width: 390, height: 844), CGSize(width: 320, height: 568), CGSize(width: 1_024, height: 768),
                     CGSize(width: 507, height: 768), CGSize(width: 390, height: 844)]
        for round in 0..<120 {
            let size = sizes[round % sizes.count]
            window.frame.size = size
            controller.view.frame = CGRect(origin: .zero, size: size)
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
            place.frame.size.width = size.width
            place.layoutIfNeeded()
            let card = controller.card.frame
            XCTAssertTrue(card.width.isFinite && card.height.isFinite && card.width > 0 && card.height > 0, "round \(round)")
            XCTAssertLessThanOrEqual(card.maxY, size.height + 0.5, "round \(round): the sheet stays on screen")
            XCTAssertGreaterThanOrEqual(card.minY, -0.5, "round \(round)")
            XCTAssertEqual(controller.surface?.bounds.width ?? 0, MsgOverlayMetrics.contentWidth(.sheet, containerWidth: size.width), accuracy: 0.5)
            XCTAssertEqual(place.content?.bounds.width ?? 0, size.width, accuracy: 0.5, "round \(round): the inline message follows its place")
        }
        assertNoFreeze(stage, monitor, "120 size changes")
        XCTAssertTrue(host.isPresenting)
        XCTAssertEqual(causes.value, [])
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testGoingToTheBackgroundAndBackOverAndOverKeepsEverythingInOrder() throws {
        let stage = Stage(self)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: 4), format: "inline_carousel", width: 358))
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        carousel.layoutIfNeeded()
        let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
        let sheet = try XCTUnwrap(stage.prepare(self, stage.cardContent(suffix: "s"), format: "bottom_sheet", width: host.contentWidth(for: .sheet)))
        stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        let center = NotificationCenter.default
        for round in 0..<150 {
            center.post(name: UIApplication.willResignActiveNotification, object: nil)
            center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            XCTAssertFalse(carousel.isAutoSwipeScheduled, "round \(round): nothing moves in the background")
            if round % 10 == 3 { center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil) }
            center.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            XCTAssertTrue(carousel.isAutoSwipeScheduled, "round \(round): and moves again in front")
            if round % 25 == 0 {
                XCTAssertTrue(stage.runtime.present(sheet, near: stage.root.view) { _ in })
                XCTAssertFalse(carousel.isAutoSwipeScheduled, "round \(round): paused under the pop-up")
                center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
                XCTAssertTrue(host.isPresenting, "round \(round): the overlay is still there after coming back")
                host.dismiss(.closeButton, animated: false)
            }
        }
        stage.drain(self)
        assertNoFreeze(stage, monitor, "150 trips to the background")
        XCTAssertFalse(place.isEmpty)
        XCTAssertEqual(stage.reports.count, 0)
        XCTAssertFalse(stage.services.breaker.isOpen)
    }

    func testAScreenThatClosesWhileItsMessageIsStillLoadingGetsNothingDrawnIntoIt() throws {
        let stage = Stage(self)
        stage.storeImage()
        weak var gone: MsgPlaceView?
        let answered = Locked(0)
        for index in 0..<30 {
            try autoreleasepool {
                // A screen opens with a place, asks for its message, and is closed before the answer comes
                let screen = UIViewController()
                let place = MsgPlaceView(frame: CGRect(x: 0, y: 0, width: 358, height: 0))
                screen.view.addSubview(place)
                stage.root.view.addSubview(screen.view)
                gone = place
                let request = try stage.request(stage.cardContent(suffix: "\(index)"), format: "inline_card", width: 358)
                MsgFault.arm(.layout, .delay(seconds: 0.02), times: 1)
                stage.runtime.prepare(request) { [weak place, weak stage] prepared in
                    answered.value += 1
                    // The place is gone: there is nothing to show the message in, and nothing is kept
                    if let place = place, let prepared = prepared { stage?.runtime.show(prepared, in: place, animated: false) }
                }
                screen.view.removeFromSuperview()
            }
        }
        wait(20, "every answer") { answered.value == 30 }
        wait(5, "the closed screens' places to be released") { gone == nil }
        XCTAssertEqual(stage.root.view.subviews.count, 0)
        stage.services.decoder.dropRecent()
        wait(5, "the pictures of messages nobody showed to be released") { stage.services.budget.usedBytes == 0 }
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testAnAnswerThatComesAfterMessagesWereSwitchedOffIsNeverShown() throws {
        let stage = Stage(self)
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        let request = try stage.request(stage.cardContent(), format: "inline_card", width: 358)
        MsgFault.arm(.layout, .delay(seconds: 0.1), times: 1)
        let answered = expectation(description: "answered")
        stage.runtime.prepare(request) { prepared in
            if let prepared = prepared { XCTAssertFalse(stage.runtime.show(prepared, in: place, animated: false)) }
            answered.fulfill()
        }
        stage.services.gate.setEnabledInApp(false)   // while the message is still being prepared
        wait(for: [answered], timeout: 10)
        XCTAssertTrue(place.isEmpty)
    }

    func testBigPicturesOnAPhoneShortOfMemoryAreRefusedNotForced() throws {
        let stage = Stage(self)
        stage.storeImage(width: 2_000, height: 2_000)   // 16 MB decoded at full size
        stage.services.budget.noteLowMemory()            // the phone just warned: a quarter of the budget is left
        // A Match my app message as wide as a large screen (a design frame stops at 480 points)
        let request = try stage.request(stage.cardContent(mode: "match_app"), format: "full_screen", width: 1_024)
        let answered = expectation(description: "answered")
        var mutable = request
        mutable.screenScale = 3
        stage.runtime.prepare(mutable) { prepared in
            XCTAssertNil(prepared, "the message is skipped rather than pushing the app out of memory")
            answered.fulfill()
        }
        wait(for: [answered], timeout: 10)
        XCTAssertEqual(stage.reports.reasons, [.memoryLow])
        XCTAssertEqual(stage.services.budget.usedBytes, 0)
        XCTAssertFalse(stage.services.breaker.isOpen, "a full phone isn't the renderer's fault")
    }

    func testAMemoryWarningLetsGoOfPicturesThatAreNotOnScreen() throws {
        let stage = Stage(self)
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        autoreleasepool {
            let shown = try? stage.prepare(self, stage.cardContent(), width: 358)
            _ = try? stage.prepare(self, stage.cardContent(suffix: "b"), width: 300)   // prepared, never shown, then dropped
            if let shown = shown { XCTAssertTrue(stage.runtime.show(shown, in: place, animated: false)) }
        }
        let before = stage.services.budget.usedBytes
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        wait(3, "the unused picture to be released") { stage.services.budget.usedBytes < before }
        XCTAssertGreaterThan(stage.services.budget.usedBytes, 0, "the picture on screen stays")
        XCTAssertFalse(place.isEmpty)
        autoreleasepool { place.clear(animated: false) }
        wait(3, "the last picture to be released") { stage.services.budget.usedBytes == 0 }
    }

    func testTheWatchdogSwitchesTheModuleOffWhenDrawingBlocksTheMainThread() throws {
        struct Slow: MsgBlockComponent {
            func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
                Thread.sleep(forTimeInterval: 0.11)   // a component that holds the main thread: never acceptable
                return UIView()
            }
        }
        let stage = Stage(self)
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        var content = stage.cardContent(picture: false)
        var root = content["root"] as! [String: Any]
        root["children"] = [stage.block("only", "divider")]
        content["root"] = root
        stage.runtime.components.register(Slow(), for: .divider)
        // Three messages that each take more than 100 ms to draw: the third switches the module off
        for index in 0..<3 {
            var copy = content
            var inner = copy["root"] as! [String: Any]
            inner["id"] = "root\(index)"
            copy["root"] = inner
            let request = try stage.request(copy, format: "inline_card", width: 358)
            var named = request
            named.message = MsgRef(id: TestIds.make("iam_", "\(index)"))
            let done = expectation(description: "prepared \(index)")
            stage.runtime.prepare(named) { prepared in
                if let prepared = prepared { stage.runtime.show(prepared, in: place, animated: false) }
                done.fulfill()
            }
            wait(for: [done], timeout: 10)
        }
        XCTAssertEqual(stage.reports.reasons, [.renderTimeout, .renderTimeout, .renderTimeout])
        XCTAssertTrue(stage.services.breaker.isOpen)
        XCTAssertEqual(stage.services.gate.drawBlock, .circuitOpen)
        wait(2, "everything to be hidden") { place.isEmpty }
        XCTAssertNil(try stage.prepare(self, stage.cardContent(picture: false, suffix: "z"), width: 358), "nothing more is drawn in this session")
    }
}
