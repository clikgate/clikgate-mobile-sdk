import XCTest
@testable import ClikgateMessages

final class ActionSafetyTests: XCTestCase {
    private let link = TestIds.make("lnk_", "A")
    private let other = TestIds.make("lnk_", "B")
    private let follow = TestIds.make("iam_", "F")
    private let program = TestIds.make("rpg_", "P")

    private var policy: MsgActionPolicy {
        var policy = MsgActionPolicy(appSchemes: ["payease"], linkHosts: ["go.payease.ng"])
        policy.messageIds = [follow]
        policy.customKeys = ["open_kyc"]
        return policy
    }

    /// Where the message's Clikgate links lead, as signed with the message.
    private var links: [String: Any] {
        [link: ["deep_link": ["path": "/offers/black-friday", "data": ["src": "msg"]], "web_url": "https://payease.ng/offers"],
         other: ["deep_link": NSNull(), "web_url": "https://payease.ng/web-only"]]
    }

    private func spec(_ json: [String: Any], links: [String: Any]? = nil) throws -> MsgActionSpec {
        let spec = try MsgActionSpec.parse(json)
        spec.resolve(links ?? self.links)
        return spec
    }

    private func check(_ json: [String: Any], _ policy: MsgActionPolicy? = nil, values: [String: String]? = [:],
                       links: [String: Any]? = nil) throws -> MsgSafeAction {
        try MsgActionSafety.check(spec(json, links: links), policy: policy ?? self.policy, values: values)
    }

    private func refused(_ json: [String: Any], _ policy: MsgActionPolicy? = nil, links: [String: Any]? = nil, file: StaticString = #filePath,
                         line: UInt = #line) -> MsgSkipReason? {
        do {
            _ = try check(json, policy, links: links)
            XCTFail("accepted: \(json)", file: file, line: line)
            return nil
        } catch {
            return error as? MsgSkipReason
        }
    }

    // MARK: What is accepted

    func testAppPathsAndTheirFallbacks() throws {
        let action = try check(["type": "deep_link", "path": "/wallet/fund?amount=5000", "fallback": ["path": "/home"]])
        XCTAssertEqual(action.target, .appPath("/wallet/fund?amount=5000", data: [:]))
        XCTAssertEqual(action.fallback, .appPath("/home", data: [:]))
        XCTAssertEqual(action.type, "deep_link")
        let web = try check(["type": "deep_link", "path": "/kyc", "fallback": ["url": "https://payease.ng/kyc"]])
        XCTAssertEqual(web.fallback, .web(URL(string: "https://payease.ng/kyc")!, inApp: true))
    }

    func testTheAppsOwnSchemeAndTheOrganisationsOwnDomains() throws {
        XCTAssertEqual(try check(["type": "deep_link", "path": "payease://wallet/fund"]).target, .appURL(URL(string: "payease://wallet/fund")!))
        XCTAssertEqual(try check(["type": "deep_link", "path": "PAYEASE://wallet"]).target, .appURL(URL(string: "PAYEASE://wallet")!))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng/x"]).target, .appURL(URL(string: "https://go.payease.ng/x")!))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://eu.go.payease.ng/x"]).target, .appURL(URL(string: "https://eu.go.payease.ng/x")!))
    }

    func testWebPages() throws {
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com/a?b=1#c"]).target, .web(URL(string: "https://example.com/a?b=1#c")!, inApp: true))
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com", "open_in": "browser", "add_utm": true]).target,
                       .web(URL(string: "https://example.com")!, inApp: false))
        // Letters outside ASCII in the path are percent-encoded, not refused
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com/caf\u{E9}"]).target, .web(URL(string: "https://example.com/caf%C3%A9")!, inApp: true))
    }

    func testAllowedWebDomainsWhenTheOrganisationSetThem() throws {
        var limited = policy
        limited.allowedWebDomains = ["payease.ng"]
        XCTAssertNoThrow(try check(["type": "web", "url": "https://payease.ng/a"], limited))
        XCTAssertNoThrow(try check(["type": "web", "url": "https://help.payease.ng/a"], limited))
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com/a"], limited), .actionUnsafe)
        XCTAssertEqual(refused(["type": "web", "url": "https://notpayease.ng/a"], limited), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/x", "fallback": ["url": "https://example.com"]], limited), .actionUnsafe)
        // A Clikgate link's own web address isn't a web button: the domain list doesn't apply to it
        XCTAssertNoThrow(try check(["type": "clikgate_link", "link_id": other], limited))
    }

    func testClikgateLinksOpenWhereTheMessagesOwnSignedLinksSay() throws {
        let action = try check(["type": "clikgate_link", "link_id": link])
        XCTAssertEqual(action.target, .appPath("/offers/black-friday", data: ["src": "msg"]))
        XCTAssertEqual(action.linkId, link)
        XCTAssertEqual(try check(["type": "clikgate_link", "link_id": other]).target, .web(URL(string: "https://payease.ng/web-only")!, inApp: true))
    }

    func testFollowOnsInvitesCustomActionsAndClose() throws {
        XCTAssertEqual(try check(["type": "message", "message_id": follow]).target, .message(id: follow))
        XCTAssertEqual(try check(["type": "referral_invite"]).target, .referralInvite(programId: nil))
        XCTAssertEqual(try check(["type": "referral_invite", "program_id": program]).target, .referralInvite(programId: program))
        XCTAssertEqual(try check(["type": "custom", "key": "open_kyc", "values": ["step": 2, "fast": true, "tier": "gold"]]).target,
                       .custom(key: "open_kyc", values: ["step": .number(2), "fast": .bool(true), "tier": .string("gold")]))
        XCTAssertEqual(try check(["type": "close"]).target, .close)
    }

    func testPlaceholdersAreFilledEncodedAndCheckedAgain() throws {
        let values = ["campaign_name": "Black Friday/../x?y=1&z", "partner_display_name": "Ade & Sons"]
        let path = try check(["type": "deep_link", "path": "/offers/{campaign_name}?from={partner_display_name}"], values: values)
        XCTAssertEqual(path.target, .appPath("/offers/Black%20Friday%2F..%2Fx%3Fy%3D1%26z?from=Ade%20%26%20Sons", data: [:]))
        let web = try check(["type": "web", "url": "https://example.com/?c={campaign_name}"], values: ["campaign_name": "a b#c"])
        XCTAssertEqual(web.target, .web(URL(string: "https://example.com/?c=a%20b%23c")!, inApp: true))
        // A value can't smuggle in a host
        let host = try check(["type": "web", "url": "https://example.com/{campaign_name}"], values: ["campaign_name": "@evil.example/"])
        XCTAssertEqual(host.target, .web(URL(string: "https://example.com/%40evil.example%2F")!, inApp: true))
        // A placeholder without a value: the action can't be made (a message with one isn't shown)
        XCTAssertThrowsError(try check(["type": "deep_link", "path": "/a/{reward_amount}"])) { XCTAssertTrue($0 is MsgNoValue) }
        XCTAssertThrowsError(try check(["type": "web", "url": "https://example.com/?c={campaign_name}"], values: ["campaign_name": ""])) {
            XCTAssertTrue($0 is MsgNoValue)
        }
        XCTAssertThrowsError(try check(["type": "custom", "key": "open_kyc", "values": ["who": "{campaign_name}"]])) { XCTAssertTrue($0 is MsgNoValue) }
        // Before anybody's values are known (a manifest's messages are looked at), a stand-in fills each
        XCTAssertEqual(try check(["type": "deep_link", "path": "/a/{reward_amount}"], values: nil).target, .appPath("/a/0", data: [:]))
        // A custom action's values are one piece each too
        XCTAssertEqual(try check(["type": "custom", "key": "open_kyc", "values": ["who": "{campaign_name}"]], values: ["campaign_name": "A/B"]).target,
                       .custom(key: "open_kyc", values: ["who": .string("A%2FB")]))
    }

    // MARK: What is refused

    func testOtherSchemesAreRefused() {
        for address in ["javascript:alert(1)", "JavaScript://x", "data:text/html,hi", "file:///etc/passwd", "http://example.com",
                        "vbscript:x", "about:blank", "blob:x", "intent://x", "tel:+234", "sms:1", "mailto:a@b.c", "otherapp://x",
                        "itms-apps://x", "ftp://example.com", "//example.com/x", "example.com", ""] {
            XCTAssertEqual(refused(["type": "web", "url": address]), .actionUnsafe, "web \(address)")
            XCTAssertEqual(refused(["type": "deep_link", "path": address]), .actionUnsafe, "deep link \(address)")
        }
    }

    func testRawIpAddressesInEverySpellingAreRefused() {
        for host in ["127.0.0.1", "10.0.0.2", "8.8.8.8", "[::1]", "[2001:db8::1]", "2130706433", "0x7f000001", "0x7f.1", "0177.0.0.1",
                     "127.1", "1.2.3", "192.168.1.1.", "0", "1"] {
            XCTAssertEqual(refused(["type": "web", "url": "https://\(host)/x"]), .actionUnsafe, host)
            XCTAssertFalse(MsgActionSafety.isDomainName(host), host)
        }
        for host in ["0x7f.0x0.0x0.0x1", "0X7F.1", "017700000001", "1.2.3.4.5", "example.0x1", "999.999.999.999", "::1", "[::ffff:127.0.0.1]"] {
            XCTAssertFalse(MsgActionSafety.isDomainName(host), host)
        }
        XCTAssertTrue(MsgActionSafety.isDomainName("example.com"))
        XCTAssertTrue(MsgActionSafety.isDomainName("1e100.net"), "a name may start with a digit; its last part may not")
        XCTAssertTrue(MsgActionSafety.isDomainName("127.0.0.1.example.com"))
    }

    func testHostsThatAreNotPlainDomainNamesAreRefused() {
        for address in ["https://intranet/x", "https://user@example.com/", "https://user:pw@example.com/", "https://example.com\\@evil.example/",
                        "https://exa mple.com/", "https://example.com/a b", "https://example.com/\u{0007}", "https://-bad.example/",
                        "https://example..com/", "https://ex_ample.com/", "https://\u{0435}xample.com/", "https://example.123/", "https:///x",
                        "https:example.com", "https://"] {
            XCTAssertEqual(refused(["type": "web", "url": address]), .actionUnsafe, address)
        }
        XCTAssertTrue(MsgActionSafety.isDomainName("xn--80ak6aa92e.com"))
        XCTAssertTrue(MsgActionSafety.isDomainName("Example.COM."))
        XCTAssertTrue(MsgActionSafety.isDomainName("a.b.c.d.example.xn--p1ai"))
        let label = String(repeating: "a", count: 63)
        XCTAssertTrue(MsgActionSafety.isDomainName(label + ".com"))
        XCTAssertFalse(MsgActionSafety.isDomainName(label + "a.com"), "64 characters in one part")
        XCTAssertTrue(MsgActionSafety.isDomainName([label, label, label, String(repeating: "a", count: 57), "com"].joined(separator: ".")), "253 in all")
        XCTAssertFalse(MsgActionSafety.isDomainName([label, label, label, String(repeating: "a", count: 58), "com"].joined(separator: ".")), "254")
        for host in ["", ".", "com", "example.", ".example.com", "example..com", "-a.example.com", "a-.example.com", "example.-com", "example.com-",
                     "exa_mple.com", "example.com.\n", "example.com\n", "exam ple.com", "example.c@m", "example.com..", "a.b\u{0}c.com"] {
            XCTAssertFalse(MsgActionSafety.isDomainName(host), host)
        }
    }

    func testDeepLinksOutsideTheAppAndItsDomainsAreRefused() {
        XCTAssertEqual(refused(["type": "deep_link", "path": "https://example.com/x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "https://go.payease.ng.evil.example/x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "https://evilgo.payease.ng/x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "//evil.example/x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a b"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a\"b"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/" + String(repeating: "a", count: 2_001)]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a", "fallback": ["path": "/b", "url": "https://example.com"]]), .actionUnsafe)
        // Until the manifest lists the organisation's domains, https deep links are refused
        XCTAssertEqual(refused(["type": "deep_link", "path": "https://go.payease.ng/x"], MsgActionPolicy(appSchemes: ["payease"])), .actionUnsafe)
    }

    func testPlaceholdersOutsideTheFixedListAreRefused() {
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a/{user_email}"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a/{campaign_name"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a/{{campaign_name}}"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com/?a={token}"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "custom", "key": "open_kyc", "values": ["a": "{secret}"]]), .actionUnsafe)
        XCTAssertTrue(MsgActionSafety.placeholdersAreKnown("/x/{goal_progress}/{reward_amount}"))
    }

    func testUnknownTypesFieldsAndThingsThatAreNotThere() {
        XCTAssertEqual(refused(["type": "open_camera"]), .unknownAction)
        XCTAssertEqual(refused([:]), .unknownAction)
        XCTAssertEqual(refused(["type": "close", "url": "https://example.com"]), .unknownAction)
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com", "javascript": "x"]), .unknownAction)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a", "fallback": ["path": "/b", "scheme": "x"]]), .unknownAction)
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com", "open_in": "popup"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": "lnk_short"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": TestIds.make("lnk_", "Z")]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "message", "message_id": TestIds.make("iam_", "Z")]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "message", "message_id": "x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "referral_invite", "program_id": "nope"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "custom", "key": "not_registered"]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "custom", "key": "Open-KYC"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "custom", "key": "open_kyc", "values": ["Bad Name": "x"]]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "custom", "key": "open_kyc", "values": ["a": String(repeating: "x", count: 201)]]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "custom", "key": "open_kyc", "values": ["a": ["nested": 1]]]), .actionUnsafe)
        var many: [String: Any] = [:]
        for index in 0..<11 { many["v\(index)"] = index }
        XCTAssertEqual(refused(["type": "custom", "key": "open_kyc", "values": many]), .actionUnsafe)
    }

    func testALinkThatWasNotSignedWithTheMessageOrIsBrokenIsRefused() {
        // Only the links signed with the message count: one it doesn't carry leads nowhere
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [:]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [other: ["deep_link": ["path": "/x"]]]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [link: ["deep_link": ["path": "//evil.example"]]]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [link: ["deep_link": NSNull(), "web_url": "http://payease.ng"]]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [link: ["deep_link": NSNull(), "web_url": NSNull()]]), .actionUnavailable)
        XCTAssertEqual(refused(["type": "clikgate_link", "link_id": link], links: [link: "https://payease.ng"]), .actionUnavailable)
    }

    func testCustomActionsAreNotCheckedAgainstKeysBeforeTheAppRegisteredAny() throws {
        var policy = self.policy
        policy.customKeys = nil
        XCTAssertNoThrow(try check(["type": "custom", "key": "anything_goes"], policy))
    }
}
