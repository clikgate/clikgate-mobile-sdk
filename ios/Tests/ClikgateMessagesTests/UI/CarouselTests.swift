import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

@MainActor
final class CarouselTests: XCTestCase {
    /// A prepared carousel in a place that is on screen.
    private func carousel(_ stage: Stage, slides: Int = 6, settings: [String: Any] = [:], rtl: Bool = false, width: CGFloat = 358)
        throws -> (carousel: MsgCarouselView, place: MsgPlaceView, prepared: MsgPrepared) {
        let prepared = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: slides, settings: settings), format: "inline_carousel",
                                                   width: width, rtl: rtl))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: width, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        carousel.layoutIfNeeded()
        return (carousel, place, prepared)
    }

    func testOnlyTheSlideOnScreenAndItsNeighboursExistAsViews() throws {
        let stage = Stage(self)
        let (carousel, _, prepared) = try carousel(stage, slides: 8)
        XCTAssertEqual(carousel.pageCount, 8)
        XCTAssertEqual(prepared.surfaces.count, 8)
        XCTAssertEqual(carousel.livePageCount, 2, "the first slide (built before the carousel was shown) and the next")
        var seen: [Int] = []
        carousel.onPageChange = { seen.append($0) }
        for page in 1..<8 {
            carousel.go(to: page, animated: false)
            XCTAssertEqual(carousel.currentPage, page)
            XCTAssertLessThanOrEqual(carousel.livePageCount, 3)
        }
        XCTAssertEqual(seen, [1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(carousel.livePageCount, 2, "the last slide and the one before")
        carousel.go(to: 99, animated: false)
        carousel.go(to: -1, animated: false)
        XCTAssertEqual(carousel.currentPage, 7)
    }

    func testFullSlidesOnAPlaceWiderThanTheColumnSnapToTheSlidesNotToThePlacesWidth() throws {
        let stage = Stage(self, size: CGSize(width: 1_024, height: 768))
        let (carousel, _, _) = try carousel(stage, slides: 3, width: 800)
        // Slides 600 wide and 8 apart: a stop every 800 points (the system's paging) would cut the second slide off
        XCTAssertFalse(carousel.scroll.isPagingEnabled)
        var target = CGPoint(x: 500, y: 0)
        carousel.scroll.contentOffset.x = 500
        carousel.scrollViewWillEndDragging(carousel.scroll, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.x, 608, "the second slide, at its own place on the track")
        carousel.scroll.contentOffset.x = 608
        carousel.scrollViewWillEndDragging(carousel.scroll, withVelocity: CGPoint(x: 2, y: 0), targetContentOffset: &target)
        XCTAssertEqual(target.x, 1_216, "a flick goes one slide on")
        // The place becomes as narrow as a phone: a slide is the place's width again, and the system pages
        carousel.frame.size.width = 358
        carousel.layoutIfNeeded()
        XCTAssertTrue(carousel.scroll.isPagingEnabled)
    }

    func testEverySlideHasTheHeightOfTheTallest() throws {
        let stage = Stage(self)
        let (carousel, place, prepared) = try carousel(stage, slides: 4)
        let heights = Set(prepared.surfaces.map { ($0.pointHeight * 100).rounded() / 100 })
        XCTAssertEqual(heights.count, 1, "the engine made every slide as tall as the tallest")
        let height = CGFloat(prepared.surfaces[0].pointHeight)
        XCTAssertEqual(place.currentHeight, height, accuracy: 0.5)
        for page in 0..<4 {
            carousel.go(to: page, animated: false)
            XCTAssertEqual(place.currentHeight, height, accuracy: 0.5, "the place never changes size while swiping")
            XCTAssertEqual(carousel.scroll.contentSize.height, height, accuracy: 0.01)
        }
    }

    func testFullWidthSlidesPageAndPeekSlidesShowTheNextOne() throws {
        let stage = Stage(self)
        let full = try carousel(stage, slides: 3).carousel
        XCTAssertTrue(full.scroll.isPagingEnabled)
        XCTAssertEqual(full.scroll.contentSize.width, 358 * 3, accuracy: 0.01)
        let peek = try carousel(stage, slides: 3, settings: ["slide_size": "peek"])
        XCTAssertFalse(peek.carousel.scroll.isPagingEnabled)
        // 32 points of the next slide and an 8-point gap: slides are 40 points narrower than the place
        XCTAssertEqual(MsgCarouselView.slideWidth(for: 358, settings: peek.prepared.layout.carousel!, pageCount: 3), 318)
        XCTAssertEqual(peek.prepared.surfaces[0].pointWidth, 318, accuracy: 0.01)
        XCTAssertEqual(stage.runtime.layoutWidth(for: peek.prepared.layout, placeWidth: 358), 318)
        // Letting go of a drag lands on a slide, never between two
        var target = CGPoint(x: 150, y: 0)
        peek.carousel.scroll.contentOffset.x = 150
        peek.carousel.scrollViewWillEndDragging(peek.carousel.scroll, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.x, 0)
        target = CGPoint(x: 170, y: 0)
        peek.carousel.scroll.contentOffset.x = 170
        peek.carousel.scrollViewWillEndDragging(peek.carousel.scroll, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.x, 326)
        peek.carousel.scrollViewWillEndDragging(peek.carousel.scroll, withVelocity: CGPoint(x: 2, y: 0), targetContentOffset: &target)
        XCTAssertEqual(target.x, 652)
    }

    /// The slides that exist as views, by their place on the track (-1 and the slide count are the wrapped
    /// neighbours), with each one's left edge as seen in the carousel and its slide id.
    private func track(_ carousel: MsgCarouselView) -> [Int: (x: CGFloat, id: String, read: Bool)] {
        var out: [Int: (x: CGFloat, id: String, read: Bool)] = [:]
        for view in carousel.scroll.subviews.compactMap({ $0 as? MsgSurfaceView }) {
            out[view.tag] = (view.frame.minX - carousel.scroll.contentOffset.x, view.surface.slideId ?? "", !view.accessibilityElementsHidden)
        }
        return out
    }

    func testCenteredPeekSlidesSitInTheMiddleWithTheWrappedNeighbourAtBothEnds() throws {
        let stage = Stage(self)
        let (carousel, _, prepared) = try carousel(stage, slides: 4, settings: ["slide_size": "centered_peek"])
        // 358 − 2 × (24 + 8): 294-point slides, 32 points in from each side, 302 points apart
        XCTAssertFalse(carousel.scroll.isPagingEnabled)
        XCTAssertEqual(MsgCarouselView.slideWidth(for: 358, settings: prepared.layout.carousel!, pageCount: 4), 294)
        XCTAssertEqual(prepared.surfaces[0].pointWidth, 294, accuracy: 0.01)
        XCTAssertEqual(stage.runtime.layoutWidth(for: prepared.layout, placeWidth: 358), 294)
        XCTAssertEqual(carousel.scroll.contentSize.width, 302 * 3 + 358, accuracy: 0.01)
        // The first slide: centred, the next one on the right and, looping, the last one on the left
        var seen = track(carousel)
        XCTAssertEqual(Set(seen.keys), [-1, 0, 1])
        XCTAssertEqual(seen[0]?.x ?? .nan, 32, accuracy: 0.01)
        XCTAssertEqual(seen[1]?.x ?? .nan, 334, accuracy: 0.01)
        XCTAssertEqual(seen[-1]?.x ?? .nan, -270, accuracy: 0.01)
        XCTAssertEqual(seen[-1]?.id, prepared.surfaces[3].slideId, "the last slide peeks left of the first")
        // Screen readers hear the current slide only, never a neighbour
        XCTAssertEqual(seen.filter { $0.value.read }.map { $0.key }, [0])
        // In the middle: two plain neighbours
        carousel.go(to: 1, animated: false)
        seen = track(carousel)
        XCTAssertEqual(carousel.scroll.contentOffset.x, 302, accuracy: 0.01)
        XCTAssertEqual(Set(seen.keys), [0, 1, 2])
        XCTAssertEqual(seen[1]?.x ?? .nan, 32, accuracy: 0.01)
        XCTAssertEqual(seen.filter { $0.value.read }.map { $0.key }, [1])
        // The last slide: the first one peeks on the right
        carousel.go(to: 3, animated: false)
        seen = track(carousel)
        XCTAssertEqual(Set(seen.keys), [2, 3, 4])
        XCTAssertEqual(seen[3]?.x ?? .nan, 32, accuracy: 0.01)
        XCTAssertEqual(seen[4]?.x ?? .nan, 334, accuracy: 0.01)
        XCTAssertEqual(seen[4]?.id, prepared.surfaces[0].slideId)
        XCTAssertEqual(seen.filter { $0.value.read }.map { $0.key }, [3])
        XCTAssertLessThanOrEqual(carousel.livePageCount, 3)
    }

    func testWithoutLoopTheEndsOfATrackAreEmpty() throws {
        let stage = Stage(self)
        let centred = try carousel(stage, slides: 3, settings: ["slide_size": "centered_peek", "loop": false]).carousel
        XCTAssertEqual(Set(track(centred).keys), [0, 1])
        centred.go(to: 2, animated: false)
        XCTAssertEqual(Set(track(centred).keys), [1, 2])
        XCTAssertEqual(track(centred)[2]?.x ?? .nan, 32, accuracy: 0.01, "the last slide stays centred")
        // "peek" looping: nothing before the first slide, and the first one after the last
        let peek = try carousel(stage, slides: 3, settings: ["slide_size": "peek"]).carousel
        XCTAssertEqual(Set(track(peek).keys), [0, 1])
        peek.go(to: 2, animated: false)
        let seen = track(peek)
        XCTAssertEqual(Set(seen.keys), [1, 2, 3])
        XCTAssertEqual(seen[2]?.x ?? .nan, 0, accuracy: 0.01)
        XCTAssertEqual(seen[3]?.x ?? .nan, 326, accuracy: 0.01)
        // Full-width slides never show a neighbour
        let full = try carousel(stage, slides: 3).carousel
        full.go(to: 2, animated: false)
        XCTAssertEqual(Set(track(full).keys), [1, 2])
    }

    func testCenteredPeekRightToLeftIsMirrored() throws {
        let stage = Stage(self)
        let (carousel, _, prepared) = try carousel(stage, slides: 3, settings: ["slide_size": "centered_peek"], rtl: true)
        // The first slide is the rightmost on the track, centred; the next one on the left, the last one on the right
        XCTAssertEqual(carousel.scroll.contentOffset.x, 302 * 2, accuracy: 0.01)
        var seen = track(carousel)
        XCTAssertEqual(Set(seen.keys), [1, 2, 3])
        XCTAssertEqual(seen[2]?.x ?? .nan, 32, accuracy: 0.01)
        XCTAssertEqual(seen[2]?.id, prepared.surfaces[0].slideId)
        XCTAssertEqual(seen[1]?.id, prepared.surfaces[1].slideId)
        XCTAssertEqual(seen[1]?.x ?? .nan, -270, accuracy: 0.01)
        XCTAssertEqual(seen[3]?.id, prepared.surfaces[2].slideId, "the last slide peeks right of the first")
        XCTAssertEqual(seen[3]?.x ?? .nan, 334, accuracy: 0.01)
        carousel.go(to: 2, animated: false)
        seen = track(carousel)
        XCTAssertEqual(Set(seen.keys), [-1, 0, 1])
        XCTAssertEqual(seen[-1]?.id, prepared.surfaces[0].slideId, "the first slide peeks left of the last")
        // "peek" right to left: the current slide at the right edge, the next one peeking on the left
        let peek = try self.carousel(stage, slides: 3, settings: ["slide_size": "peek"], rtl: true)
        seen = track(peek.carousel)
        XCTAssertEqual(Set(seen.keys), [1, 2])
        XCTAssertEqual(seen[2]?.x ?? .nan, 40, accuracy: 0.01)
        XCTAssertEqual(seen[1]?.x ?? .nan, -286, accuracy: 0.01)
        peek.carousel.go(to: 2, animated: false)
        seen = track(peek.carousel)
        XCTAssertEqual(Set(seen.keys), [-1, 0, 1])
        XCTAssertEqual(seen[-1]?.id, peek.prepared.surfaces[0].slideId)
        XCTAssertEqual(seen[-1]?.x ?? .nan, -286, accuracy: 0.01)
    }

    func testCenteredPeekSnapsToASlideAndMovesByItself() throws {
        let stage = Stage(self)
        let (carousel, _, _) = try carousel(stage, slides: 3, settings: ["slide_size": "centered_peek", "slide_gap": 16, "side_inset": 40])
        // 358 − 2 × (40 + 16) = 246; 262 apart
        var target = CGPoint(x: 120, y: 0)
        carousel.scroll.contentOffset.x = 120
        carousel.scrollViewWillEndDragging(carousel.scroll, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.x, 0)
        carousel.scroll.contentOffset.x = 140
        carousel.scrollViewWillEndDragging(carousel.scroll, withVelocity: .zero, targetContentOffset: &target)
        XCTAssertEqual(target.x, 262)
        carousel.scrollViewWillEndDragging(carousel.scroll, withVelocity: CGPoint(x: 2, y: 0), targetContentOffset: &target)
        XCTAssertEqual(target.x, 524)
        carousel.scroll.contentOffset.x = 0
        carousel.go(to: 0, animated: false)
        for expected in [1, 2, 0] {
            carousel.fire()
            wait(3, "slide \(expected), arrived") {
                carousel.currentPage == expected && abs(carousel.scroll.contentOffset.x - 262 * CGFloat(expected)) < 0.5
            }
            XCTAssertEqual(track(carousel)[expected]?.x ?? .nan, 56, accuracy: 0.5, "centred")
        }
    }

    func testASlideCornerRadiusClipsEachSlide() throws {
        let stage = Stage(self)
        let round = try carousel(stage, slides: 3, settings: ["slide_size": "centered_peek", "slide_corner_radius": 12]).carousel
        let views = round.scroll.subviews.compactMap { $0 as? MsgSurfaceView }
        XCTAssertEqual(views.count, 3)
        for view in views {
            XCTAssertEqual(view.layer.cornerRadius, 12)
            XCTAssertTrue(view.layer.masksToBounds)
        }
        let square = try carousel(stage, slides: 3, settings: ["slide_size": "centered_peek"]).carousel
        XCTAssertTrue(square.scroll.subviews.compactMap { $0 as? MsgSurfaceView }.allSatisfy { $0.layer.cornerRadius == 0 })
    }

    func testUnknownCarouselSettingsStillShowTheCarousel() throws {
        let stage = Stage(self)
        let (carousel, _, prepared) = try carousel(stage, slides: 3, settings: ["slide_size": "stacked", "slide_gap": 99, "side_inset": "wide",
                                                                                 "slide_corner_radius": 2.5, "bounce": true])
        XCTAssertEqual(prepared.layout.carousel?.slideSize, .peek)
        XCTAssertEqual(prepared.surfaces[0].pointWidth, 318, accuracy: 0.01, "read as the default peek")
        XCTAssertEqual(carousel.pageCount, 3)
    }

    func testRightToLeftStartsAtTheRightAndSwipesTheOtherWay() throws {
        let stage = Stage(self)
        let (carousel, _, _) = try carousel(stage, slides: 4, rtl: true)
        XCTAssertEqual(carousel.currentPage, 0)
        XCTAssertEqual(carousel.scroll.contentOffset.x, 358 * 3, accuracy: 0.01, "the first slide is the rightmost")
        carousel.go(to: 1, animated: false)
        XCTAssertEqual(carousel.scroll.contentOffset.x, 358 * 2, accuracy: 0.01)
        XCTAssertEqual(carousel.currentPage, 1)
    }

    func testItMovesByItselfOnlyWhileEveryConditionHolds() throws {
        let stage = Stage(self)
        let (carousel, place, _) = try carousel(stage, slides: 4)
        carousel.refreshAutoSwipe()
        XCTAssertTrue(carousel.conditions.isOnScreen)
        XCTAssertTrue(carousel.isAutoSwipeScheduled)

        // Under a pop-up message
        let first = NSObject(), second = NSObject()   // two scenes, each with a pop-up open
        stage.ambient.setOverlay(open: true, for: first)
        stage.ambient.setOverlay(open: true, for: second)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        stage.ambient.setOverlay(open: false, for: first)
        XCTAssertFalse(carousel.isAutoSwipeScheduled, "the other pop-up is still open")
        stage.ambient.setOverlay(open: false, for: second)
        XCTAssertTrue(carousel.isAutoSwipeScheduled)

        // In the background
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(carousel.isAutoSwipeScheduled)

        // While the person touches it, and until 5 seconds after
        carousel.scrollViewWillBeginDragging(carousel.scroll)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        carousel.scrollViewDidEndDragging(carousel.scroll, willDecelerate: false)
        XCTAssertTrue(carousel.isAutoSwipeScheduled)

        // Off screen: scrolled away, hidden, or its screen gone
        place.frame.origin.y = stage.window.bounds.height + 50
        carousel.refreshAutoSwipe()
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        place.frame.origin.y = 100
        carousel.refreshAutoSwipe()
        XCTAssertTrue(carousel.isAutoSwipeScheduled)
        place.isHidden = true
        carousel.refreshAutoSwipe()
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        place.isHidden = false
        carousel.refreshAutoSwipe()
        XCTAssertTrue(carousel.isAutoSwipeScheduled)
        place.removeFromSuperview()
        XCTAssertFalse(carousel.isAutoSwipeScheduled, "leaving the window stops the timer at once")
        stage.root.view.addSubview(place)
        wait(2, "the timer to start again") { carousel.isAutoSwipeScheduled }
    }

    func testItLooksAtItsConditionsAgainWhenAnAssistiveFocusMovesAndNeverMovesUnderOne() throws {
        let stage = Stage(self)
        let (carousel, _, _) = try carousel(stage, slides: 4)
        carousel.refreshAutoSwipe()
        // Nothing assistive runs in the tests' app, and nothing of the kind has its focus anywhere in it
        XCTAssertFalse(stage.ambient.screenReader)
        XCTAssertFalse(carousel.conditions.screenReader)
        XCTAssertTrue(carousel.isAutoSwipeScheduled)
        // A focus that moves (VoiceOver, Switch Control, a keyboard with Full Keyboard Access) is heard of: every
        // listener looks again, the carousel among them
        var looked = 0
        let owner = NSObject()
        stage.ambient.listen(owner) { looked += 1 }
        NotificationCenter.default.post(name: UIAccessibility.elementFocusedNotification, object: nil)
        XCTAssertEqual(looked, 1)
        XCTAssertTrue(carousel.isAutoSwipeScheduled, "still nothing focused: it goes on")
        // Under a screen reader, a switch or such a focus, it never moves by itself, whatever else holds
        var conditions = carousel.conditions
        XCTAssertNotNil(MsgAutoSwipe.nextMove(conditions, interval: 4, sinceTouchEnded: nil))
        conditions.screenReader = true
        XCTAssertNil(MsgAutoSwipe.nextMove(conditions, interval: 4, sinceTouchEnded: nil))
        stage.ambient.stopListening(owner)
    }

    func testScrollingItOffScreenInsideAScrollViewStopsTheTimerWithoutAnyPolling() throws {
        let stage = Stage(self)
        let (carousel, place, _) = try carousel(stage, slides: 3)
        let page = UIScrollView(frame: stage.root.view.bounds)
        page.contentSize = CGSize(width: page.bounds.width, height: 4_000)
        stage.root.view.addSubview(page)
        place.removeFromSuperview()
        page.addSubview(place)
        wait(2, "the timer to start") { carousel.isAutoSwipeScheduled }
        page.contentOffset.y = 2_000   // the person scrolls the screen: the carousel is far above now
        wait(2, "the timer to stop") { !carousel.isAutoSwipeScheduled }
        page.contentOffset.y = 0
        wait(2, "the timer to start again") { carousel.isAutoSwipeScheduled }
    }

    func testSwipeOnlyCarouselsAndSingleSlidesNeverMoveByThemselves() throws {
        let stage = Stage(self)
        let manual = try carousel(stage, slides: 3, settings: ["movement": "swipe"]).carousel
        manual.refreshAutoSwipe()
        XCTAssertFalse(manual.isAutoSwipeScheduled)
        XCTAssertEqual(manual.conditions.movesByItself, false)
        let alone = MsgCarouselView(pageCount: 1, settings: MsgCarouselSettings(), slideHeight: 100, isRTL: false, ambient: stage.ambient,
                                    guardian: stage.services.guardian, message: stage.message) { _ in UIView() }
        alone.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        stage.root.view.addSubview(alone)
        alone.layoutIfNeeded()
        alone.refreshAutoSwipe()
        XCTAssertFalse(alone.isAutoSwipeScheduled)
        XCTAssertFalse(alone.scroll.isScrollEnabled)
    }

    func testWhenTheTimerRunsOutItShowsTheNextSlideAndLoops() throws {
        let stage = Stage(self)
        let (carousel, _, _) = try carousel(stage, slides: 3)
        for expected in [1, 2, 0, 1] {
            carousel.fire()
            wait(3, "slide \(expected)") { carousel.currentPage == expected }
            XCTAssertTrue(carousel.isAutoSwipeScheduled, "and the next move is counted down")
        }
        let once = try self.carousel(stage, slides: 2, settings: ["loop": false]).carousel
        once.fire()
        wait(3, "the last slide") { once.currentPage == 1 }
        once.fire()
        spin(0.4)
        XCTAssertEqual(once.currentPage, 1, "no loop: it stays on the last slide")
        XCTAssertFalse(once.isAutoSwipeScheduled)
    }

    func testAMoveArrivesEvenWhereNothingAnimates() throws {
        let stage = Stage(self)
        let (carousel, _, _) = try carousel(stage, slides: 3)
        var pages: [Int] = []
        carousel.onPageChange = { pages.append($0) }

        // An app (or a UI test) that switched animations off: the slide is shown at once
        UIView.setAnimationsEnabled(false)
        addTeardownBlock { @MainActor in UIView.setAnimationsEnabled(true) }
        carousel.go(to: 1, animated: true)
        XCTAssertEqual(carousel.currentPage, 1)
        XCTAssertEqual(pages, [1])
        UIView.setAnimationsEnabled(true)

        // With animations on, the move arrives by itself, or is put in place when the screen isn't being drawn;
        // either way it is there soon after the time a move takes, exactly once
        carousel.go(to: 2, animated: true)
        wait(MsgCarouselView.moveSeconds + 2, "slide 2") { carousel.currentPage == 2 }
        spin(MsgCarouselView.moveSeconds + 0.2)
        XCTAssertEqual(pages, [1, 2])
        XCTAssertEqual(carousel.scroll.contentOffset.x, carousel.scroll.bounds.width * 2, accuracy: 0.5)
        XCTAssertLessThanOrEqual(carousel.livePageCount, 3)
    }

    func testDotsUnderTheSlidesAddToThePlacesHeight() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: 3), format: "inline_carousel", width: 358))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        let dots = UIView()
        var pages: [Int] = []
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false) { carousel in
            carousel.setFooter(dots, height: 20)
            carousel.onPageChange = { pages.append($0) }
        })
        let slides = CGFloat(prepared.surfaces[0].pointHeight)
        XCTAssertEqual(place.currentHeight, slides + 20, accuracy: 0.5)
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        carousel.layoutIfNeeded()
        XCTAssertEqual(dots.frame, CGRect(x: 0, y: slides, width: 358, height: 20))
        carousel.go(to: 2, animated: false)
        XCTAssertEqual(pages, [2])
    }

    func testACarouselWithOneSlideLeftShowsAsASingleMessageWithItsTap() throws {
        final class Performer: MsgActionPerforming {
            var blocks: [String?] = []
            func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { blocks.append(blockId) }
        }
        let stage = Stage(self)
        let performer = Performer()
        stage.runtime.performer = performer
        var content = stage.carouselContent(slides: 2)
        var slides = content["slides"] as! [[String: Any]]
        slides[0]["tap_action"] = ["type": "deep_link", "path": "/offers"]
        content["slides"] = slides
        var request = try stage.request(content, format: "inline_carousel", width: 358)
        request.layout.slides.removeLast()   // the other slide's dates have passed
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { result.value = $0; done.fulfill() }
        wait(for: [done], timeout: 10)
        let prepared = try XCTUnwrap(result.value)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        let surface = try XCTUnwrap(place.content as? MsgSurfaceView, "one slide is a plain message, not a carousel")
        surface.onSurfaceTap?()
        XCTAssertEqual(performer.blocks, ["s0"])
    }

    func testScreenReadersHaveTheCarouselAsOneAdjustableElementWhateverItsIndicator() throws {
        for indicator in ["none", "dots", "counter"] {
            let stage = Stage(self)
            let (carousel, _, _) = try carousel(stage, slides: 3, settings: ["indicator": indicator])
            // The dots or the counter, where there are any, are only a picture
            var visible: MsgCarouselIndicator?
            if indicator != "none" {
                let made = MsgCarouselIndicator(style: indicator == "dots" ? .dots : .counter, carousel: carousel, active: MsgDesignFrameStyles.ink,
                                                inactive: MsgDesignFrameStyles.faint)
                carousel.setFooter(made, height: MsgCarouselIndicator.height)
                carousel.frame.size.height = carousel.totalHeight
                carousel.layoutIfNeeded()
                visible = made
            }
            XCTAssertEqual(visible?.isAccessibilityElement, indicator == "none" ? nil : false, indicator)
            let element = try XCTUnwrap(carousel.adjuster, indicator)
            XCTAssertTrue(element.isAccessibilityElement, indicator)
            XCTAssertTrue(element.accessibilityTraits.contains(.adjustable), indicator)
            XCTAssertEqual(element.accessibilityLabel, "Slide 1 of 3", indicator)
            // As large as the carousel, under its slides: a touch on a slide still finds the slide's own elements
            let frame = element.convert(element.bounds, to: carousel)
            XCTAssertEqual(frame.minX, 0, accuracy: 0.01, indicator)
            XCTAssertEqual(frame.minY, 0, accuracy: 0.01, indicator)
            XCTAssertEqual(frame.width, carousel.bounds.width, accuracy: 0.01, indicator)
            XCTAssertEqual(frame.height, carousel.bounds.height, accuracy: 0.01, indicator)
            XCTAssertTrue(carousel.subviews.first === element, indicator)
            // Swiping up and down moves without touching the slides, and says where it is
            element.accessibilityIncrement()
            XCTAssertEqual(carousel.currentPage, 1, indicator)
            XCTAssertEqual(element.accessibilityLabel, "Slide 2 of 3", indicator)
            element.accessibilityIncrement()
            element.accessibilityIncrement()
            XCTAssertEqual(carousel.currentPage, 2, "no further than the last slide")
            element.accessibilityDecrement()
            XCTAssertEqual(carousel.currentPage, 1, indicator)
            // A swipe of the slides themselves is heard too
            carousel.go(to: 0, animated: false)
            XCTAssertEqual(element.accessibilityLabel, "Slide 1 of 3", indicator)
            // It draws nothing, and what it holds is a picture of a point, not one of the whole carousel
            XCTAssertNotNil(element.window, indicator)
            XCTAssertEqual(element.layer.bounds.size, CGSize(width: 1, height: 1), indicator)
        }
    }

    func testASlideThatCannotBeBuiltHidesTheWholeCarousel() throws {
        let stage = Stage(self)
        let (carousel, place, _) = try carousel(stage, slides: 5)
        XCTAssertFalse(place.isEmpty)
        MsgFault.arm(.componentMake, .error(nil))
        carousel.go(to: 3, animated: false)   // slides 2, 3 and 4 have to be built now
        // At once the carousel shows nothing and stops moving
        XCTAssertTrue(carousel.isHidden)
        XCTAssertEqual(carousel.livePageCount, 0)
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        XCTAssertEqual(stage.reports.reasons, [.faultInjected])
        // The place collapses on the next turn of the main thread, never inside the call that failed
        XCTAssertFalse(place.isEmpty)
        wait(2, "the place to collapse") { place.isEmpty }
        MsgFault.disarmAll()
    }

    func testASlideThatFailsInsideALayoutPassIsTakenOutAfterThePass() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: 4), format: "inline_carousel", width: 358))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))   // the first slide is built
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        var heights: [CGFloat] = []
        place.onHeightChange = { height, _ in heights.append(height) }
        // The screen's layout pass gives the carousel its width; the next slide is built inside that pass, and fails
        MsgFault.arm(.componentMake, .error(nil))
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        MsgFault.disarmAll()
        XCTAssertEqual(stage.reports.reasons, [.faultInjected])
        XCTAssertTrue(carousel.isHidden, "nothing of it is seen any more")
        // The pass is over, and nothing was taken out of the screen or resized inside it
        XCTAssertTrue(place.content === carousel)
        XCTAssertTrue(carousel.superview === place)
        XCTAssertEqual(heights, [])
        wait(2, "the place to collapse after the pass") { place.isEmpty }
        XCTAssertEqual(heights, [0])
        XCTAssertNil(carousel.superview)
    }

    func testACarouselLetsGoOfEverythingWhenItsPlaceIsCleared() throws {
        let stage = Stage(self)
        weak var carouselView: MsgCarouselView?
        var place: MsgPlaceView?
        try autoreleasepool {
            let made = try carousel(stage, slides: 6)
            carouselView = made.carousel
            place = made.place
            for page in 0..<6 { made.carousel.go(to: page, animated: false) }
            XCTAssertGreaterThan(stage.services.budget.usedBytes, 0)
            made.place.clear(animated: false)
        }
        stage.services.decoder.dropRecent()
        wait(3, "the carousel to be released") { carouselView == nil }
        wait(3, "its pictures to be released") { stage.services.budget.usedBytes == 0 }
        XCTAssertNotNil(place)
    }
}
