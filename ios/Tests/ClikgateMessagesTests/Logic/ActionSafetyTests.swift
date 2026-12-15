import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class ActionSafetyTests: XCTestCase {
    private let link = TestIds.make("lnk_", "A")
    private let other = TestIds.make("lnk_", "B")
    private let follow = TestIds.make("iam_", "F")
    private let program = TestIds.make("rpg_", "P")

    private var policy: MsgActionPolicy {
        var policy = MsgActionPolicy(appSchemes: ["payease"])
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

    func testTheAppsOwnSchemeAndAnAppLinkInItsWebForm() throws {
        XCTAssertEqual(try check(["type": "deep_link", "path": "payease://wallet/fund"]).target, .appURL(URL(string: "payease://wallet/fund")!))
        XCTAssertEqual(try check(["type": "deep_link", "path": "payease://wallet/fund?amount=5000"]).target,
                       .appURL(URL(string: "payease://wallet/fund?amount=5000")!))
        // A scheme is written in small letters, as the app registered it
        XCTAssertEqual(refused(["type": "deep_link", "path": "PAYEASE://wallet"]), .actionUnsafe)
        // An app link in its web form is the page that its path and parameters name: the phone opens that page
        // itself, whatever the host, and asks nobody where the address leads
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng/x"]).target, .appPath("/x", data: [:]))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://eu.go.payease.ng/x"]).target, .appPath("/x", data: [:]))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng/wallet/fund?amount=5000&src=msg"]).target,
                       .appPath("/wallet/fund?amount=5000&src=msg", data: [:]))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng"]).target, .appPath("/", data: [:]))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng/"]).target, .appPath("/", data: [:]))
        XCTAssertEqual(try check(["type": "deep_link", "path": "https://go.payease.ng?ref=bf"]).target, .appPath("/?ref=bf", data: [:]))
        // The same as a fallback
        let action = try check(["type": "deep_link", "path": "payease://kyc", "fallback": ["path": "https://go.payease.ng/home"]])
        XCTAssertEqual(action.fallback, .appPath("/home", data: [:]))
    }

    func testWebPages() throws {
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com/a?b=1#c"]).target, .web(URL(string: "https://example.com/a?b=1#c")!, inApp: true))
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com", "open_in": "browser", "add_utm": true]).target,
                       .web(URL(string: "https://example.com")!, inApp: false))
        // An address is written in printable ASCII: a letter outside it comes percent-encoded, as the signer signs it
        XCTAssertEqual(try check(["type": "web", "url": "https://example.com/caf%C3%A9"]).target, .web(URL(string: "https://example.com/caf%C3%A9")!, inApp: true))
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com/caf\u{E9}"]), .actionUnsafe)
        // The narrow written form of a web address: a path, parameters and a fragment
        for address in ["https://example.com", "https://example.com/", "https://example.com/a/b/", "https://example.com/a.b/c~d/e_f-g",
                        "https://example.com/a!$&'()*+,;=:@b", "https://example.com/...", "https://example.com/.a/b.", "https://example.com/%41%7e",
                        "https://example.com?a=1", "https://example.com/?a", "https://example.com/p?a=1&b=&c&d=x/y?z:@!$'()*+,;",
                        "https://example.com/p?a=%20%26&b={campaign_name}x{reward_amount}", "https://example.com#", "https://example.com/#top",
                        "https://example.com/p?a=1#frag-1.2_3~", "https://a.b.c.example.xn--p1ai/x", "https://1e100.net/", "https://127.0.0.1.example.com/"] {
            XCTAssertNoThrow(try check(["type": "web", "url": address], values: nil), address)
        }
        for address in [
            // The host: no port, no capital letter, no trailing dot, no placeholder, no user name
            "https://example.com:8443/", "https://example.com:443", "https://Example.com/", "https://EXAMPLE.COM", "https://example.com./x",
            "https://{campaign_name}.example.com/", "https://example.{campaign_name}/", "https://a@example.com/",
            // The path: no empty segment but a last one, no `.` or `..`, no escape for `/`, a backslash, `.` or a control character,
            // no placeholder, no character outside its list
            "https://example.com//", "https://example.com/a//b", "https://example.com/.", "https://example.com/a/../b", "https://example.com/a/./b",
            "https://example.com/a%2Fb", "https://example.com/a%2fb", "https://example.com/a%5Cb", "https://example.com/%2E%2E/x",
            "https://example.com/a%00", "https://example.com/a%1F", "https://example.com/a%7F", "https://example.com/a%zz", "https://example.com/a%4",
            "https://example.com/{campaign_name}", "https://example.com/a b", "https://example.com/a\"b", "https://example.com/a<b", "https://example.com/a[b]",
            "https://example.com/a|b", "https://example.com/a^b", "https://example.com/a`b",
            // The parameters: at least one, each name once and of its characters, nothing after a last `&`
            "https://example.com/?", "https://example.com/?a=1&", "https://example.com/?&a=1", "https://example.com/?a=1&&b=2", "https://example.com/?a=1&a=2",
            "https://example.com/?a&b&a", "https://example.com/?a=1&b=2&a", "https://example.com/?=1", "https://example.com/?a!=1", "https://example.com/?{campaign_name}=1",
            "https://example.com/?a=%00", "https://example.com/?a=%7f", "https://example.com/?a=1 2", "https://example.com/?a=<", "https://example.com/?a={Name}",
            "https://example.com/?a={}", "https://example.com/?a=%", "https://example.com/?" + String(repeating: "a", count: 101) + "=1",
            // The fragment: a name's characters only, and only one `#`
            "https://example.com/#a/b", "https://example.com/#a?b", "https://example.com/#a#b", "https://example.com/#{campaign_name}", "https://example.com/#a b",
            // And an escape that isn't valid UTF-8 once it is decoded
            "https://example.com/%FF", "https://example.com/?a=%C3",
        ] {
            XCTAssertEqual(refused(["type": "web", "url": address]), .actionUnsafe, address)
        }
        // A name may stand twice as a value, and a `?` in a value starts no parameters
        XCTAssertNoThrow(try check(["type": "web", "url": "https://example.com/?a=b&b=a"]))
        XCTAssertNoThrow(try check(["type": "web", "url": "https://example.com/?a=x?b&b=1"]))
        XCTAssertNoThrow(try check(["type": "web", "url": "https://example.com/?ab=1&a=2&b=3"]))
        // 2,000 characters at most
        XCTAssertNoThrow(try check(["type": "web", "url": "https://example.com/" + String(repeating: "a", count: 1_980)]))
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com/" + String(repeating: "a", count: 1_981)]), .actionUnsafe)
    }

    /// The web addresses of the signing core's vectors (the server SDKs' `addresses.json`, beside the corpus that
    /// `CLIKGATE_SIGNING_CORPUS` names): a phone reads an address exactly when the reference does.
    func testEveryWebAddressOfTheVectorsIsReadOrNotAsTheySay() throws {
        guard let corpus = ProcessInfo.processInfo.environment["CLIKGATE_SIGNING_CORPUS"], !corpus.isEmpty else { throw XCTSkip("no vectors named") }
        let file = URL(fileURLWithPath: corpus).deletingLastPathComponent().appendingPathComponent("addresses.json")
        let vectors = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let cases = try XCTUnwrap(vectors["web"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 53)
        for item in cases {
            let address = try XCTUnwrap(item["address"] as? String)
            let read = (try? MsgActionSafety.check(MsgActionSpec.parse(["type": "web", "url": address]), policy: policy, values: nil)) != nil
            // (A phone fills only the five placeholders it knows: an address with any other isn't opened)
            let wanted = item["read"] != nil && !(item["read"] is NSNull) && MsgActionSafety.placeholdersAreKnown(address)
            XCTAssertEqual(read, wanted, "\(address): \(item["problem"] ?? "read")")
        }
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
        let path = try check(["type": "deep_link", "path": "/offers?c={campaign_name}&from={partner_display_name}"], values: values)
        XCTAssertEqual(path.target, .appPath("/offers?c=Black%20Friday%2F..%2Fx%3Fy%3D1%26z&from=Ade%20%26%20Sons", data: [:]))
        // The same page written as an https address and as a link on the app's scheme
        let form = try check(["type": "deep_link", "path": "https://go.payease.ng/offers?c={campaign_name}"], values: values)
        XCTAssertEqual(form.target, .appPath("/offers?c=Black%20Friday%2F..%2Fx%3Fy%3D1%26z", data: [:]))
        let own = try check(["type": "deep_link", "path": "payease://offers?c={campaign_name}"], values: values)
        XCTAssertEqual(own.target, .appURL(URL(string: "payease://offers?c=Black%20Friday%2F..%2Fx%3Fy%3D1%26z")!))
        // A value fills a parameter and nothing else: a page isn't named by a value
        XCTAssertEqual(refused(["type": "deep_link", "path": "/offers/{campaign_name}"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/offers?{campaign_name}=1"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "{campaign_name}://offers"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "https://{campaign_name}.payease.ng/offers"]), .actionUnsafe)
        let web = try check(["type": "web", "url": "https://example.com/?c={campaign_name}"], values: ["campaign_name": "a b#c"])
        XCTAssertEqual(web.target, .web(URL(string: "https://example.com/?c=a%20b%23c")!, inApp: true))
        // A value can't smuggle in a host: it only ever fills a parameter's value, as one piece
        let host = try check(["type": "web", "url": "https://example.com/?next={campaign_name}"], values: ["campaign_name": "@evil.example/"])
        XCTAssertEqual(host.target, .web(URL(string: "https://example.com/?next=%40evil.example%2F")!, inApp: true))
        XCTAssertEqual(refused(["type": "web", "url": "https://example.com/{campaign_name}"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "web", "url": "https://{campaign_name}.example.com/"]), .actionUnsafe)
        // A placeholder without a value: the action can't be made (a message with one isn't shown)
        XCTAssertThrowsError(try check(["type": "deep_link", "path": "/a?r={reward_amount}"])) { XCTAssertTrue($0 is MsgNoValue) }
        XCTAssertThrowsError(try check(["type": "web", "url": "https://example.com/?c={campaign_name}"], values: ["campaign_name": ""])) {
            XCTAssertTrue($0 is MsgNoValue)
        }
        XCTAssertThrowsError(try check(["type": "custom", "key": "open_kyc", "values": ["who": "{campaign_name}"]])) { XCTAssertTrue($0 is MsgNoValue) }
        // Before anybody's values are known (a manifest's messages are looked at), a stand-in fills each
        XCTAssertEqual(try check(["type": "deep_link", "path": "/a?r={reward_amount}"], values: nil).target, .appPath("/a?r=0", data: [:]))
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
                     "127.1", "1.2.3", "192.168.1.1.", "0", "1", "0x7f.0x0.0x0.0x1", "0X7F.1", "017700000001", "1.2.3.4.5", "example.0x1",
                     "999.999.999.999", "::1", "[::ffff:127.0.0.1]"] {
            XCTAssertEqual(refused(["type": "web", "url": "https://\(host)/x"]), .actionUnsafe, host)
        }
        // (A name may start with a digit; its last part may not)
        for host in ["example.com", "1e100.net", "127.0.0.1.example.com"] {
            XCTAssertNoThrow(try check(["type": "web", "url": "https://\(host)/x"]), host)
        }
    }

    func testHostsThatAreNotPlainDomainNamesAreRefused() {
        for address in ["https://intranet/x", "https://user@example.com/", "https://user:pw@example.com/", "https://example.com\\@evil.example/",
                        "https://exa mple.com/", "https://example.com/a b", "https://example.com/\u{0007}", "https://-bad.example/",
                        "https://example..com/", "https://ex_ample.com/", "https://\u{0435}xample.com/", "https://example.123/", "https:///x",
                        "https:example.com", "https://"] {
            XCTAssertEqual(refused(["type": "web", "url": address]), .actionUnsafe, address)
        }
        func isHost(_ host: String) -> Bool { (try? check(["type": "web", "url": "https://\(host)/x"])) != nil }
        XCTAssertTrue(isHost("xn--80ak6aa92e.com"))
        XCTAssertTrue(isHost("a.b.c.d.example.xn--p1ai"))
        // Written in small letters, with no dot after it
        XCTAssertFalse(isHost("Example.COM."))
        XCTAssertFalse(isHost("Example.com"))
        XCTAssertFalse(isHost("example.com."))
        let label = String(repeating: "a", count: 63)
        XCTAssertTrue(isHost(label + ".com"))
        XCTAssertFalse(isHost(label + "a.com"), "64 characters in one part")
        XCTAssertTrue(isHost([label, label, label, String(repeating: "a", count: 57), "com"].joined(separator: ".")), "253 in all")
        XCTAssertFalse(isHost([label, label, label, String(repeating: "a", count: 58), "com"].joined(separator: ".")), "254")
        for host in ["", ".", "com", "example.", ".example.com", "example..com", "-a.example.com", "a-.example.com", "example.-com", "example.com-",
                     "exa_mple.com", "example.com.\n", "example.com\n", "exam ple.com", "example.c@m", "example.com..", "a.b\u{0}c.com"] {
            XCTAssertFalse(isHost(host), host)
        }
    }

    func testADeepLinkOpensThePageItsAddressNamesAndNothingElse() throws {
        // No list of hosts decides which https deep link is opened: the host is compared with nothing, and the
        // page is the one the path names. (The organisation's signer decided which addresses it signs.)
        for address in ["https://example.com/x", "https://go.payease.ng.evil.example/x", "https://evilgo.payease.ng/x", "https://go.payease.ng/x"] {
            XCTAssertEqual(try check(["type": "deep_link", "path": address], MsgActionPolicy(appSchemes: ["payease"])).target, .appPath("/x", data: [:]))
            XCTAssertEqual(try check(["type": "deep_link", "path": address], MsgActionPolicy()).target, .appPath("/x", data: [:]))
        }
        // What isn't a host, or names no page, opens nothing
        for address in ["https://192.168.1.10/x", "https://[::1]/x", "https://localhost/x", "https://Example.com/x", "https://user@example.com/x",
                        "https://example.com:8443/x", "https://example.com\\x", "https://example.com/x#top", "https://example.com#top",
                        "https://example.com/x/", "https://example.com//evil.example", "https://example.com/a/../b", "https://example.com/a%20b",
                        "https://example.com/x?to=a%26b", "https://example.com/x?a=1&a=2", "https://example.com/x?", "https://example.com/x?a=1&",
                        "https://example.com./x", "https://-a.example.com/x", "https://example.c0m1.9/x", "HTTPS://example.com/x", "http://example.com/x",
                        "https:/example.com/x", "https:example.com/x", "https://", "https:///x", "https://example.com/x y", "https://example.com/é"] {
            XCTAssertEqual(refused(["type": "deep_link", "path": address]), .actionUnsafe, address)
        }
        XCTAssertEqual(refused(["type": "deep_link", "path": "//evil.example/x"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a b"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a\"b"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/" + String(repeating: "a", count: 2_001)]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link"]), .actionUnsafe)
        XCTAssertEqual(refused(["type": "deep_link", "path": "/a", "fallback": ["path": "/b", "url": "https://example.com"]]), .actionUnsafe)
        // An app path: segments of letters, digits and `. _ ~ -`, none empty, none `.` or `..`; parameters by
        // name, each once; no fragment
        for path in ["/", "/a", "/a/b-c/d_e/f.g/h~i", "/a?x=1", "/a?x", "/a?x=", "/a?x=1&y=2", "/?x=1", "/a?x=a+b", "/a?x=%20%C3%A9", "/a?x={campaign_name}",
                     "/..a", "/a..", "/...", "/" + String(repeating: "a", count: 1_999)] {
            XCTAssertTrue(MsgActionSafety.isAppPath(path), path)
        }
        for path in ["", "a", "//", "//a", "/a/", "/a//b", "/.", "/..", "/a/./b", "/a/../b", "/a#b", "/a?x=1#b", "/a b", "/a\\b", "/a?", "/a?&", "/a?x=1&", "/a?=1",
                     "/a?x=1&x=2", "/a?x=1&y=2&x", "/a?x=a&b=c&x=d", "/a?x=a/b", "/a?x=a:b", "/a?x=%26", "/a?x=%3D", "/a?x=%3d", "/a?x=%23", "/a?x=%3F",
                     "/a?x=%2F", "/a?x=%2f", "/a?x=%25", "/a?x=%00", "/a?x=%1F", "/a?x=%7F", "/a?x=%7f", "/a?x=%GG", "/a?x=%2", "/a?x=%FF", "/a?x=%C3",
                     "/a?x=1?y=2", "/a%20b", "/a;b", "/a=b", "/a&b", "/a/{campaign_name}", "/a?x={Campaign}", "/a?x={}", "payease://a", "/é",
                     "/a?" + String(repeating: "n", count: 101) + "=1"] {
            XCTAssertFalse(MsgActionSafety.isAppPath(path), path)
        }
        XCTAssertTrue(MsgActionSafety.isAppPath("/a?" + String(repeating: "n", count: 100) + "=1"))
        // A link on a scheme: the scheme is one this app registered itself and none of those that lead out of an
        // app, whoever registered them; something follows it, and reads as an app path
        let schemes = MsgActionPolicy(appSchemes: ["payease", "payease-dev", "tel", "intent", "whatsapp", "https", "http", "mailto", "fb"])
        XCTAssertEqual(try check(["type": "deep_link", "path": "payease-dev://home"], schemes).target, .appURL(URL(string: "payease-dev://home")!))
        for address in ["tel://08031234567", "intent://scan", "whatsapp://send?text=hi", "https://a/b", "http://example.com/x", "mailto://a", "fb://profile",
                        "otherapp://wallet", "payease://", "payease:///wallet", "payease://?x=1", "payease:wallet", "payease:/wallet", "payease://wallet#top",
                        "payease://wallet//fund", "payease://wallet/", "Payease://wallet", "1payease://wallet", "javascript:alert(1)", "://wallet"] {
            XCTAssertEqual(refused(["type": "deep_link", "path": address], schemes), .actionUnsafe, address)
        }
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
