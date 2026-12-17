import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The paths an app lists as the ones it opens. A listed path is the path itself, or a pattern: `:name` or `{name}`
/// stands for any one segment, and a last segment `*` for whatever follows. A path is matched as the dashboard
/// matches it when it warns about a button: segment by segment, with the parameters and the slashes around it set
/// aside.
final class PathPatternTests: XCTestCase {
    /// Every path the tables below are asked about.
    private static let paths = [
        "/wallet/fund", "/wallet/fund?amount=5000", "/wallet/fund/", "/wallet/fund/?amount=5000", "/wallet", "/wallet/fund/now",
        "/product/42", "/product/42?ref=a", "/product", "/product/", "/product/42/reviews", "/offers/black-friday", "/offers",
        "/help", "/help/", "/help/a", "/help/a/b", "/helpdesk", "/new/screen", "/", "/kyc", "/kyc/start",
        "/shop/7/item/9", "/shop/7/item", "/shop/7/items/9", "/a/b", "/a/b/c/d", "/a/bc", "/a.b/c", "/axb/c", "/Wallet/fund",
        "/product/42/x", "/promo/1/x", "/home",
    ]

    /// What the app listed, and which of ``paths`` are then known (every other one isn't).
    private func check(_ listed: [String], known: [String], line: UInt = #line) {
        XCTAssertTrue(Set(known).isSubset(of: Self.paths), "a path the table doesn't hold", line: line)
        for path in Self.paths {
            XCTAssertEqual(MsgActionSafety.isKnown(path, listed), known.contains(path), "\(path) with \(listed)", line: line)
        }
    }

    func testAListedPathIsKnownWhateverItsParametersAndItsLastSlash() {
        check(["/offers", "/wallet"], known: ["/wallet", "/offers"])
        // A path listed with parameters or a last slash is the path before them
        check(["/wallet/fund?amount=5000", "/kyc/"],
              known: ["/wallet/fund", "/wallet/fund?amount=5000", "/wallet/fund/", "/wallet/fund/?amount=5000", "/kyc"])
        // A dot in a listed path is a dot, and a capital letter is another letter
        check(["/a.b/c"], known: ["/a.b/c"])
        check(["/wallet/fund"], known: ["/wallet/fund", "/wallet/fund?amount=5000", "/wallet/fund/", "/wallet/fund/?amount=5000"])
        check(["/"], known: ["/"])
        check([], known: [])
    }

    func testANamedSegmentStandsForAnyOneSegment() {
        check(["/wallet/fund", "/product/:id", "/offers/{slug}", "/help/*"],
              known: ["/wallet/fund", "/wallet/fund?amount=5000", "/wallet/fund/", "/wallet/fund/?amount=5000", "/product/42", "/product/42?ref=a",
                      "/offers/black-friday", "/help", "/help/", "/help/a", "/help/a/b"])
        // Each named segment is one segment, in its own place: no more and no fewer
        check(["/shop/:shop/item/{item}"], known: ["/shop/7/item/9"])
        // One named segment alone is any path of one segment, the app's first page among them
        check(["/:screen"], known: ["/wallet", "/product", "/product/", "/offers", "/help", "/help/", "/helpdesk", "/", "/kyc", "/home"])
    }

    func testALastStarStandsForWhateverFollowsTheSegmentsBeforeIt() {
        check(["/a/b/*"], known: ["/a/b", "/a/b/c/d"])
        check(["/help/*"], known: ["/help", "/help/", "/help/a", "/help/a/b"])
        // A star alone is every path
        check(["/*"], known: Self.paths)
        // The segments before a star are taken as they are written: a name among them names nothing
        check(["/product/:id/*", "/promo/{id}/*"], known: [])
    }

    func testOnlyAPathOrAPatternOfOneCanBeListed() {
        for good in ["/", "/wallet", "/wallet/fund", "/wallet/fund/", "/wallet/fund?amount=5000", "/product/:id", "/product/{id}", "/product/:id/reviews",
                     "/shop/:shop/item/{item}", "/help/*", "/*", "/a.b/c-d_e~f", "/product/:product_id"] {
            XCTAssertTrue(MsgActionSafety.isPathPattern(good), good)
        }
        for bad in ["", "wallet", "//wallet", "/wallet//fund", "/wallet fund", "/wallet/../fund", "/./wallet", "/wallet/..", "/product/:", "/product/{}", "/product/{id", "/product/id}",
                    "/product/:id:x", "/pro:duct", "/help/*/more", "/help/**", "/help*", "/he*lp", "https://pay.example.com/wallet", "payease://wallet",
                    "/product/:id?x=<y>", "/wallet\n", "/wallet/{a b}"] {
            XCTAssertFalse(MsgActionSafety.isPathPattern(bad), bad)
        }
    }
}
