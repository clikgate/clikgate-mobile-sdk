import XCTest
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateEngage

/// `referrals.createLink()` without a program ID: the default programme, its own saved link, and its errors.
final class DefaultProgramLinkTests: XCTestCase {
    static let program = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRS"
    static let link = "POST /v1/sdk/referrals/link"
    var rig: EngageRig!

    override func setUp() { super.setUp(); rig = EngageRig() }

    func testWithoutAProgramIdTheBodyHasNoProgramIdAndTheLinkIsSavedUnderItsOwnKey() async throws {
        rig.transport.on(Self.link, .fixture("referral_link_response"))
        let l = try await rig.referrals.createLink()
        XCTAssertEqual(l.code, "ADA42X")
        XCTAssertEqual(l.programId, Self.program)
        let body = rig.transport.requests(Self.link)[0].json
        XCTAssertNil(body["program_id"])
        XCTAssertEqual(body as NSDictionary, EFixtures.json("referral_link_request_default") as NSDictionary)
        XCTAssertEqual(rig.host.savedLink("default").0?["code"] as? String, "ADA42X")
        XCTAssertNil(rig.host.savedLink(Self.program).0, "never mixed with the programme named by ID")
    }

    func testTheDefaultSavedLinkAnswersOnlyTheDefaultCase() async throws {
        rig.host.saveLink("default", EFixtures.json("referral_link_response"), token: "user_42")
        rig.transport.on(Self.link, .json(#"{"error":{"type":"server","code":"server_error","message":"down"}}"#, status: 503))
        rig.transport.on("GET /v1/sdk/referrals/me/link", .offline)
        let saved = try await rig.referrals.createLink()
        XCTAssertEqual(saved.code, "ADA42X")
        _ = await expectEngageError(ClikgateError.serverError) { try await rig.referrals.createLink(programId: Self.program) }
        XCTAssertTrue(rig.transport.requests(Self.link).contains { $0.json["program_id"] as? String == Self.program })
    }

    func testAnExplicitProgramStillSendsItsId() async throws {
        rig.transport.on(Self.link, .fixture("referral_link_response"))
        _ = try await rig.referrals.createLink(programId: Self.program, displayName: "Ada")
        XCTAssertEqual(rig.transport.requests(Self.link)[0].json as NSDictionary,
                       EFixtures.json("referral_link_request_program") as NSDictionary)
        XCTAssertNotNil(rig.host.savedLink(Self.program).0)
        XCTAssertNil(rig.host.savedLink("default").0)
    }

    func testNoDestinationIsTyped() async throws {
        rig.transport.on(Self.link, .fixture("error_no_destination", status: 409))
        let e = await expectEngageError(ClikgateError.noDestination) { try await rig.referrals.createLink() }
        XCTAssertEqual(e?.status, 409)
        XCTAssertEqual(e?.message, "Add your website or app to start sharing referral links.")
    }

    func testPlanFeatureUnavailableNamesTheFeature() async throws {
        rig.transport.on(Self.link, .fixture("error_plan_feature_unavailable", status: 403))
        let e = await expectEngageError(ClikgateError.planFeatureUnavailable) { try await rig.referrals.createLink() }
        XCTAssertEqual(e?.status, 403)
        XCTAssertEqual(e?.feature, "referrals")
        XCTAssertTrue(rig.host.reports.isEmpty, "not a switched-off feature")
    }

    func testABlankProgramIdIsStillRefused() async throws {
        _ = await expectEngageError(ClikgateError.invalidArgument) { try await rig.referrals.createLink(programId: " ") }
        XCTAssertTrue(rig.transport.requests.isEmpty)
    }
}
