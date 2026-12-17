import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// UIKit and the URL loading system ask a delegate, by name, whether it answers to each call. The module's
/// delegates answer to a handful of calls each and don't name the delegate protocols (which would put those
/// protocols' whole lists of calls into the SDK). These tests hold each name to the protocol's own, so a call
/// could never go unanswered because of a misspelt name.
@MainActor
final class DelegateNameTests: XCTestCase {
    func testTheCarouselIsItsScrollViewsDelegateAndAnswersToTheCallsItHandles() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.carouselContent(slides: 4), format: "inline_carousel", width: 358))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        place.frame.size.height = place.currentHeight
        place.layoutIfNeeded()
        let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
        carousel.layoutIfNeeded()
        XCTAssertTrue(carousel.scroll.delegate === carousel, "also after it was laid out")
        for name in [#selector(UIScrollViewDelegate.scrollViewDidScroll(_:)), #selector(UIScrollViewDelegate.scrollViewWillBeginDragging(_:)),
                     #selector(UIScrollViewDelegate.scrollViewWillEndDragging(_:withVelocity:targetContentOffset:)),
                     #selector(UIScrollViewDelegate.scrollViewDidEndDragging(_:willDecelerate:)),
                     #selector(UIScrollViewDelegate.scrollViewDidEndDecelerating(_:))] {
            XCTAssertTrue(carousel.responds(to: name), NSStringFromSelector(name))
        }
        // And UIKit does call it: the scroll view moves, the carousel hears of it and is on the next slide
        carousel.scrollViewWillBeginDragging(carousel.scroll)   // held: it doesn't move by itself meanwhile
        var pages: [Int] = []
        carousel.onPageChange = { pages.append($0) }
        carousel.scroll.contentOffset = CGPoint(x: carousel.scroll.bounds.width, y: 0)
        XCTAssertEqual(carousel.currentPage, 1)
        XCTAssertEqual(pages, [1])
    }

    func testASheetsControllerIsItsSwipesDelegateAndAnswersToTheCallsItHandles() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(mode: "match_app", picture: false, suffix: "s"), format: "bottom_sheet", width: 390))
        let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
        XCTAssertTrue(stage.runtime.present(prepared, near: stage.root.view) { _ in })
        let controller = try XCTUnwrap(host.controller)
        let pan = try XCTUnwrap(controller.card.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first, "a sheet can be swiped away")
        XCTAssertTrue(pan.delegate === controller)
        for name in [#selector(UIGestureRecognizerDelegate.gestureRecognizerShouldBegin(_:)),
                     #selector(UIGestureRecognizerDelegate.gestureRecognizer(_:shouldRecognizeSimultaneouslyWith:))] {
            XCTAssertTrue(controller.responds(to: name), NSStringFromSelector(name))
        }
        host.dismiss(.hostGone, animated: false)
    }

    func testTheSessionsDelegatesAnswerToTheCallsTheyHandle() {
        // (That the session really makes these calls is in the image fetcher's own tests: a redirect is refused, a
        // body that is too long is dropped while it arrives)
        let redirect = #selector(URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:))
        let fetcher = MsgURLSessionAssetFetcher { _, completion in completion(nil) }
        for name in [redirect, #selector(URLSessionTaskDelegate.urlSession(_:task:didCompleteWithError:)),
                     #selector(URLSessionDataDelegate.urlSession(_:dataTask:didReceive:completionHandler:)),
                     NSSelectorFromString("URLSession:dataTask:didReceiveData:")] {
            XCTAssertTrue(fetcher.responds(to: name), NSStringFromSelector(name))
        }
        XCTAssertTrue(MsgLiveServer().responds(to: redirect), "the message calls never follow a redirect either")
    }

    func testALayerMadeStillAnimatesNothingByItself() {
        let layer = CALayer()
        XCTAssertNil(layer.actions)
        MsgGeometry.still(layer)
        for key in ["bounds", "position", "contents", "path"] {
            XCTAssertTrue(layer.actions?[key] is NSNull, key)
            XCTAssertNil(layer.action(forKey: key), key)
        }
    }
}
