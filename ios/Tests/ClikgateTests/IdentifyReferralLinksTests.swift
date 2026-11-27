import XCTest
@testable import Clikgate

/// The identify answer's `referral_links` are saved for the signed-in customer, so Engage's `myLink` answers
/// without a request; one identify at a time.
final class IdentifyReferralLinksTests: XCTestCase {
    var h: Harness!
    let server = StubServer.shared
    let program = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRS"
    let other = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRT"

    override func setUp() {
        super.setUp()
        server.reset()
        h = Harness()
        stubHappyPath()
        server.on("POST /v1/sdk/identify", .fixture("identify_response_referral_links"))
    }

    override func tearDown() { h.cleanUp(); super.tearDown() }

    private func startedCore() async -> ClikgateCore {
        let core = h.makeCore()
        await core.start(startTimers: false)
        return core
    }

    private func code(_ core: ClikgateCore, _ key: String) -> String? {
        JSON.object(core.links.link(key).0)?.str("code")
    }

    func testIdentifySavesEachLinkAndTheDefaultOneUnderItsOwnKey() async {
        let core = await startedCore()
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400")
        XCTAssertEqual(code(core, program), "ADA42X")
        XCTAssertEqual(code(core, other), "ADA42Y")
        XCTAssertEqual(code(core, "default"), "ADA42X")
    }

    func testAVerifiedListReplacesTheSavedLinks() async throws {
        let core = await startedCore()
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400")
        var only = Fixtures.json("identify_response_referral_links")
        only["referral_links"] = [(only["referral_links"] as! [Any])[1]]
        server.on("POST /v1/sdk/identify", .json(String(data: try JSONSerialization.data(withJSONObject: only), encoding: .utf8)!))
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954401")
        XCTAssertNil(code(core, program), "a removed link goes away")
        XCTAssertNil(code(core, "default"))
        XCTAssertEqual(code(core, other), "ADA42Y")
    }

    func testAnUnverifiedIdentifyNeverWipesTheSavedLinks() async {
        let core = await startedCore()
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400")
        server.on("POST /v1/sdk/identify", .fixture("identify_response_referral_links_unverified"))
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954401")
        XCTAssertEqual(code(core, program), "ADA42X")
        XCTAssertEqual(code(core, other), "ADA42Y")
    }

    func testAnOlderServerKeepsTheSavedLinks() async {
        let core = await startedCore()
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400")
        server.on("POST /v1/sdk/identify", .fixture("identify_response"))
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954401")
        XCTAssertEqual(code(core, program), "ADA42X")
    }

    func testAnotherCustomerNeverGetsThePreviousAnswer() async {
        let core = await startedCore()
        var slow = StubResponse.fixture("identify_response_referral_links")
        slow.delay = 0.3
        server.on("POST /v1/sdk/identify", slow, .fixture("identify_response"))
        let first = Task { await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400") }
        await eventually { self.server.requests("POST /v1/sdk/identify").count == 1 }
        await core.identifyUser(label: nil, customerId: "user_77", identityToken: nil)
        await first.value
        _ = try? await core.requestContext()
        XCTAssertNil(core.links.link(program).0)
    }

    func testACallWhileTheIdentifyIsOnItsWayWaitsForItWithoutASecondRequest() async throws {
        let core = await startedCore()
        var slow = StubResponse.fixture("identify_response_referral_links")
        slow.delay = 0.3
        server.on("POST /v1/sdk/identify", slow)
        let identify = Task { await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400") }
        await eventually { self.server.requests("POST /v1/sdk/identify").count == 1 }
        XCTAssertNil(core.links.link(program).0)
        _ = try await core.requestContext()
        XCTAssertEqual(code(core, program), "ADA42X", "the links came with the identify it waited for")
        XCTAssertEqual(server.requests("POST /v1/sdk/identify").count, 1)
        await identify.value
    }

    func testTrackingOffSavesNothing() async {
        let core = await startedCore()
        await core.setTrackingEnabled(false)
        await core.identifyUser(label: nil, customerId: "user_42", identityToken: "sig.1760954400")
        XCTAssertNil(core.links.link(program).0)
    }
}
