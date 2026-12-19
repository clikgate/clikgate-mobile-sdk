import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The failures a guard can't catch: a frozen screen, memory that only grows, views that outlive their screen.
/// Each test drives the real path (prepare in the background, build on the main thread, show, take down) many
/// times and checks three things: nothing held the main thread for 100 ms, nothing is left alive, and nothing was
/// reported as failed.
@MainActor
final class StressTests: XCTestCase {
    private func assertNoFreeze(_ stage: Stage, _ monitor: StallMonitor, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        monitor.stop()
        let own = stage.services.guardian.longestMainThreadMilliseconds
        print("STALL \(what): longest piece of message work on the main thread \(String(format: "%.1f", own)) ms; longest hold by the module's code \(String(format: "%.1f", monitor.longestMilliseconds)) ms; longest hold by anything \(String(format: "%.1f", monitor.longestWholeMilliseconds)) ms (\(monitor.longestWholeHold))")
        XCTAssertLessThan(own, MsgLimits.mainThreadMilliseconds, "\(what): message work held the main thread", file: file, line: line)
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, "\(what): the module's code held the main thread (\(monitor.longestHold))", file: file, line: line)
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
            // The main thread gets a turn after every round, as it does between two of an app's screens: the watch
            // on it then times one showing and clearing, never a run of rounds the test makes it do without a break
            // (ten of them took as long as 150 ms on a busy machine, with no piece of message work over 10 ms)
            spin(0.001)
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
                ThreadRunningClock.busy(0.11)   // a component that holds the main thread: never acceptable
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

/// The story player under the same three checks: nothing left alive, nothing running while the app is away,
/// nothing holding the main thread.
@MainActor
final class StoryStressTests: XCTestCase {
    func testOpeningAndClosingFiftyStoriesLeaksNothingAndNeverFreezes() throws {
        let s = StoryStage(self, manual: false)
        // The first story warms the fonts and the image code, as the app's own first screen would have
        autoreleasepool {
            s.openThree(self)
            s.host.dismiss(MsgStoryEnd.close, animated: false)
        }
        s.closed = []
        s.stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        var windows = NSHashTable<UIWindow>.weakObjects(), surfaces = NSHashTable<UIView>.weakObjects(), controllers = NSHashTable<UIViewController>.weakObjects()
        let reasons = [MsgStoryEnd.close, MsgStoryEnd.swipe, MsgStoryEnd.back, MsgStoryEnd.gone, MsgStoryEnd.action]
        for round in 0..<50 {
            autoreleasepool {
                let parts = (0..<(1 + round % 4)).map { s.part("r\(round)p\($0)") }
                XCTAssertTrue(s.open([s.story("S\(round)", parts)]), "round \(round)")
                if round % 7 == 3 {
                    // Closed before it ever came up
                    s.host.dismiss(MsgStoryEnd.gone)
                } else {
                    wait(10, "round \(round) to open") { s.host.isOpen }
                    windows.add(s.host.window)
                    controllers.add(s.host.controller)
                    surfaces.add(s.host.currentSurface)
                    if round % 3 == 0, parts.count > 1 {
                        s.host.next()
                        wait(10, "round \(round) to move on") { s.host.position?.part == 1 }
                        surfaces.add(s.host.currentSurface)
                    }
                    if round % 4 == 0 { spin(0.03) }
                    s.host.dismiss(reasons[round % reasons.count], animated: round % 5 != 0)
                }
                wait(5, "round \(round) to close") { !s.host.isBusy }
            }
        }
        XCTAssertEqual(s.closed.count, 50)
        monitor.stop()
        let own = s.stage.services.guardian.longestMainThreadMilliseconds
        print("STALL 50 stories: longest piece of message work on the main thread \(String(format: "%.1f", own)) ms; longest hold by the module's code \(String(format: "%.1f", monitor.longestMilliseconds)) ms; longest hold by anything \(String(format: "%.1f", monitor.longestWholeMilliseconds)) ms (\(monitor.longestWholeHold))")
        XCTAssertLessThan(own, MsgLimits.mainThreadMilliseconds, "message work held the main thread")
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, "the module's code held the main thread (\(monitor.longestHold))")
        s.stage.services.decoder.dropRecent()
        wait(5, "every story window, screen and part to be released") {
            autoreleasepool { windows.allObjects.isEmpty && controllers.allObjects.isEmpty && surfaces.allObjects.isEmpty }
        }
        wait(5, "every prepared part to be released") { s.picturesHeld == 0 }
        wait(5, "every decoded picture to be released") { s.stage.services.budget.usedBytes == 0 }
        XCTAssertFalse(s.stage.ambient.overlayIsOpen)
        XCTAssertEqual(s.stage.reports.count, 0)
        XCTAssertFalse(s.stage.services.breaker.isOpen)
        windows = .weakObjects(); surfaces = .weakObjects(); controllers = .weakObjects()
    }

    func testThePlayerItselfIsReleasedWithItsStory() {
        weak var gone: MsgStoryHost?
        weak var clock: MsgStoryClock?
        autoreleasepool {
            let s = StoryStage(self, manual: false)
            s.openThree(self)
            gone = s.host
            clock = s.host.clock
            s.host.dismiss(MsgStoryEnd.close, animated: false)
            s.stage.runtime.storyHost = nil
        }
        wait(5, "the player and its clock to be released") { gone == nil && clock == nil }
    }

    func testNoTimerRunsWhileTheAppIsInTheBackgroundHoweverOftenItGoesThere() {
        // Real time here: nothing may fire while away, and the part's time goes on where it was
        let s = StoryStage(self, manual: false)
        s.openThree(self, milliseconds: [3_000, 3_000, 3_000])
        let monitor = StallMonitor()
        s.stage.services.guardian.resetMeasurements()
        for round in 0..<40 {
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            if round % 2 == 0 { NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }
            XCTAssertFalse(s.host.clock.isRunning, "round \(round)")
            let gone = s.host.clock.elapsedMilliseconds
            spin(round == 0 ? 3.3 : 0.01)   // once for longer than the part's whole time
            XCTAssertEqual(s.host.clock.elapsedMilliseconds, gone, "round \(round): no time went by while away")
            XCTAssertEqual(s.host.position?.part, 0, "round \(round)")
            NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            XCTAssertTrue(s.host.clock.isRunning, "round \(round)")
            spin(0.005)
        }
        monitor.stop()
        print("STALL 40 rounds in and out of the background: longest piece of message work on the main thread \(String(format: "%.1f", s.stage.services.guardian.longestMainThreadMilliseconds)) ms; longest hold by the module's code \(String(format: "%.1f", monitor.longestMilliseconds)) ms; longest hold by anything \(String(format: "%.1f", monitor.longestWholeMilliseconds)) ms (\(monitor.longestWholeHold))")
        XCTAssertEqual(s.log, ["part 0/0 first"])
        XCTAssertLessThan(s.stage.services.guardian.longestMainThreadMilliseconds, MsgLimits.mainThreadMilliseconds)
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, monitor.longestHold)
        // In front again, it goes on and moves to the next part when its time is up
        wait(6, "the part's time to run out") { s.host.position?.part == 1 }
        XCTAssertEqual(s.closed, [])
        XCTAssertEqual(s.stage.reports.count, 0)
    }

    func testTappingThroughStoriesAsFastAsAFingerCanNeverFreezesOrBreaks() {
        let s = StoryStage(self)
        let stories = (0..<4).map { story in s.story("S\(story)", (0..<10).map { s.part("s\(story)p\($0)") }) }
        autoreleasepool {
            XCTAssertTrue(s.open(stories))
            wait(10, "the story to open") { s.host.isOpen }
        }
        s.stage.services.guardian.resetMeasurements()
        let monitor = StallMonitor()
        var taps = 0
        while s.closed.isEmpty, taps < 400 {
            autoreleasepool {
                // Mostly on, sometimes back, sometimes before the last tap's part has come up
                s.tap(s.free(taps % 9 == 4 && (s.host.position?.part ?? 0) > 1 ? 0.1 : 0.8))
                taps += 1
                if taps % 3 != 0 { spin(0.01) }
                if taps % 50 == 0 { NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil) }
            }
        }
        wait(10, "the row to end") { s.closed == ["end"] }
        monitor.stop()
        print("STALL story taps: \(taps) taps; longest piece of message work on the main thread \(String(format: "%.1f", s.stage.services.guardian.longestMainThreadMilliseconds)) ms; longest hold by the module's code \(String(format: "%.1f", monitor.longestMilliseconds)) ms; longest hold by anything \(String(format: "%.1f", monitor.longestWholeMilliseconds)) ms (\(monitor.longestWholeHold))")
        XCTAssertLessThan(s.stage.services.guardian.longestMainThreadMilliseconds, MsgLimits.mainThreadMilliseconds)
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, monitor.longestHold)
        XCTAssertEqual(s.log.filter { $0.hasPrefix("left") }, ["left 0/9 next watched", "left 1/9 next watched", "left 2/9 next watched", "left 3/9 end watched"],
                       "each story was left at its end, for the next one")
        XCTAssertEqual(s.stage.reports.count, 0)
        wait(10, "every picture to be given back") { s.picturesHeld == 0 }
    }
}
