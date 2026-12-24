import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Reading manifests, and the rules the phone applies itself: schedule, phone conditions, quiet screens, priority,
/// carousel slides and the limits kept on the phone.
final class ManifestAndRulesTests: XCTestCase {
    // MARK: Manifest

    func testAManifestIsReadWithItsSettingsPolicyAndMessages() throws {
        let goal = TestManifest.overlay(TestIds.make("iam_", "G"), trigger: ["type": "goal_reached", "goal_key": "kyc_done"],
                                        extra: ["goal_reached_at": "2026-11-30T17:59:00+00:00", "priority": "high"])
        let manifest = try TestManifest.parsed([TestManifest.card(), goal], extra: ["goals_done": ["signed_up"],
                                                                                    "limits_reset_at": "2026-11-29T00:00:00Z"],
                                               signing: TestSigner().signing(paired: true))
        XCTAssertTrue(manifest.active)
        XCTAssertEqual(manifest.remoteState, .active)
        // The manifest's own list of link hosts (`pay.example.com` here) decides nothing: a deep link written as
        // an https address is the page that its path names, whatever its host, and the phone asks nobody
        let policy = manifest.policy(schemes: ["payease"], customKeys: [])
        for host in ["pay.example.com", "elsewhere.example.org"] {
            let spec = try MsgActionSpec.parse(["type": "deep_link", "path": "https://\(host)/wallet/fund?amount=5000"])
            XCTAssertEqual(try MsgActionSafety.check(spec, policy: policy, values: [:]).target, .appPath("/wallet/fund?amount=5000", data: [:]))
        }
        XCTAssertNil(manifest.settings.allowedWebDomains)
        XCTAssertEqual(manifest.settings.quietScreens, ["checkout"])
        XCTAssertEqual(manifest.settings.overlaysPerSession, 1)
        XCTAssertEqual(manifest.values["campaign_name"], "Black Friday")
        XCTAssertEqual(manifest.goalsDone, ["signed_up"])
        XCTAssertNotNil(manifest.limitsResetAt)
        XCTAssertEqual(manifest.entries.count, 2)
        let entry = try XCTUnwrap(manifest.entry(TestIds.make("iam_", "G")))
        XCTAssertEqual(entry.trigger?.kind, MsgTrigger.goalReached)
        XCTAssertEqual(entry.trigger?.goalKey, "kyc_done")
        XCTAssertNotNil(entry.goalReachedAt)
        XCTAssertEqual(entry.priority, 2)
        XCTAssertEqual(entry.words("pcm")["t_title"], "Put moni for wallet")
    }

    func testAMessageThisSDKCantReadIsLeftOutWithItsReasonAndTheRestIsUsed() throws {
        var newer = TestManifest.card(TestIds.make("iam_", "N"))
        newer["content"] = ["schema_version": 3, "root": [:]]
        var unknown = TestManifest.card(TestIds.make("iam_", "U"))
        unknown["content"] = ["schema_version": 1, "root": ["id": "r", "type": "container", "children": [["id": "x", "type": "video"]]]]
        let manifest = try TestManifest.parsed([newer, unknown, TestManifest.card()])
        XCTAssertEqual(manifest.entries.map { $0.id }, [TestIds.make("iam_", "C")])
        XCTAssertEqual(Set(manifest.skipped.map { $0.1 }), [.schemaVersionUnsupported, .unknownBlock])
    }

    func testAnInactiveManifestCarriesItsReasonAndNothingElse() throws {
        let manifest = try TestManifest.read(["schema_version": 1, "active": false, "reason": "paused", "refresh_seconds": 5,
                                              "messages": [TestManifest.card()]])
        XCTAssertEqual(manifest.remoteState, .inactive(.paused))
        XCTAssertTrue(manifest.entries.isEmpty)
        // `refresh_seconds` is for older SDKs: this one asks whether anything changed, every 180 seconds by default
        let check = MsgVersionCheck(MsgNoServer(), gate: MsgGate(host: FakeHost(), breaker: MsgBreaker()), guardian: MsgGuard())
        XCTAssertEqual(check.effective, 180, "refresh_seconds is ignored; never more than once a minute")
        XCTAssertThrowsError(try TestManifest.read(["schema_version": 2, "active": true]))
    }

    func testTheImageFileForThePhonesDensityIsChosen() throws {
        let sha = { (c: Character) in String(repeating: c, count: 64) }
        func file(_ c: Character, _ bytes: Int) -> [String: Any] { ["sha256": sha(c), "bytes": bytes] }
        let two = TestIds.make("ias_", "A"), small = TestIds.make("ias_", "B"), middle = TestIds.make("ias_", "C"), broken = TestIds.make("ias_", "D")
        let card = TestManifest.card(extra: ["assets": [
            ["asset_id": two, "variants": ["1x": file("a", 10), "3x": file("c", 30)]],
            ["asset_id": small, "variants": ["1x": file("d", 10), "2x": file("e", 20)]],
            ["asset_id": middle, "variants": ["2x": file("f", 20)]],
            ["asset_id": broken, "variants": ["1x": ["sha256": "not a checksum", "bytes": 10], "2x": ["sha256": sha("b")], "3x": file("9", 30)]],
        ]])
        let entry = try XCTUnwrap(TestManifest.parsed([card]).entries.first)
        XCTAssertEqual(entry.asset(two, scale: 1)?.sha256, sha("a"))
        XCTAssertEqual(entry.asset(two, scale: 1)?.bytes, 10)
        XCTAssertEqual(entry.asset(two, scale: 2)?.sha256, sha("c"), "the nearest larger when the exact one is missing")
        XCTAssertEqual(entry.asset(two, scale: 3)?.sha256, sha("c"))
        XCTAssertEqual(entry.asset(two, scale: 2.5)?.sha256, sha("c"), "a density in between counts as the next one up")
        XCTAssertEqual(entry.asset(small, scale: 3)?.sha256, sha("e"), "the largest when there is none as large")
        XCTAssertEqual(entry.asset(small, scale: 2)?.sha256, sha("e"))
        XCTAssertEqual(entry.asset(small, scale: 0.5)?.sha256, sha("d"))
        XCTAssertEqual((1...3).map { entry.asset(middle, scale: Double($0))?.sha256 }, [sha("f"), sha("f"), sha("f")])
        XCTAssertEqual(entry.asset(broken, scale: 1)?.sha256, sha("9"), "a file without a checksum or a size isn't one")
        XCTAssertNil(entry.asset(TestIds.make("ias_", "Z"), scale: 2), "an image the message doesn't have")
    }

    // MARK: Rules

    func testTheScheduleHoldsDatesDaysAndHoursInItsTimeZone() throws {
        let lagos = try XCTUnwrap(TimeZone(identifier: "Africa/Lagos"))
        let monday9 = try XCTUnwrap(MsgJSON.date("2026-11-30T08:30:00Z"))   // Monday 09:30 in Lagos
        let schedule = MsgSchedule()
        XCTAssertTrue(MsgRules.scheduleAllows(schedule, now: monday9))
        schedule.startsAt = monday9.addingTimeInterval(60)
        XCTAssertFalse(MsgRules.scheduleAllows(schedule, now: monday9), "not started")
        schedule.startsAt = nil
        schedule.endsAt = monday9
        XCTAssertFalse(MsgRules.scheduleAllows(schedule, now: monday9), "over")
        schedule.endsAt = nil
        schedule.timeZone = lagos
        schedule.days = [1]
        XCTAssertTrue(MsgRules.scheduleAllows(schedule, now: monday9))
        schedule.days = [6, 7]
        XCTAssertFalse(MsgRules.scheduleAllows(schedule, now: monday9))
        schedule.days = []
        schedule.hoursFrom = 9
        schedule.hoursTo = 10
        XCTAssertTrue(MsgRules.scheduleAllows(schedule, now: monday9))
        schedule.hoursFrom = 22
        schedule.hoursTo = 6
        XCTAssertFalse(MsgRules.scheduleAllows(schedule, now: monday9), "overnight hours")
    }

    func testThePhoneChecksAppVersionAndLanguageConditions() {
        let version = MsgCondition(type: "app_version", op: "gte", value: "3.4")
        let yoruba = MsgCondition(type: "app_language", values: ["yo"])
        let notEnglishPhone = MsgCondition(type: "phone_language", values: ["en"], negate: true)
        let all = MsgConditions(matchAll: true, items: [version, yoruba, notEnglishPhone])
        XCTAssertTrue(MsgRules.conditionsAllow(all, appVersion: "3.4.0", appLanguage: "yo-NG", phoneLanguage: "fr"))
        XCTAssertFalse(MsgRules.conditionsAllow(all, appVersion: "3.3.9", appLanguage: "yo-NG", phoneLanguage: "fr"))
        XCTAssertFalse(MsgRules.conditionsAllow(all, appVersion: "3.5", appLanguage: "yo", phoneLanguage: "en-GB"))
        let any = MsgConditions(matchAll: false, items: [version, yoruba])
        XCTAssertTrue(MsgRules.conditionsAllow(any, appVersion: "1.0", appLanguage: "yo", phoneLanguage: "en"))
        XCTAssertFalse(MsgRules.conditionsAllow(any, appVersion: nil, appLanguage: "en", phoneLanguage: "en"))
        XCTAssertTrue(MsgRules.conditionsAllow(nil, appVersion: nil, appLanguage: "en", phoneLanguage: "en"))
        XCTAssertEqual(MsgRules.compareVersions("10.0", "9.9.9"), 1)
        XCTAssertEqual(MsgRules.compareVersions("3.4", "3.4.0"), 0)
        XCTAssertFalse(MsgRules.languageMatches("en", ["en-NG"]), "a regional value doesn't match the base language")
    }

    func testVersionsCompareByTheNumberEachPartStartsWith() {
        XCTAssertEqual(MsgRules.compareVersions("3.10", "3.9"), 1)
        XCTAssertEqual(MsgRules.compareVersions("3.4.1-beta", "3.4.1"), 0)
        XCTAssertEqual(MsgRules.compareVersions("3.4b2", "3.5"), -1)
        XCTAssertEqual(MsgRules.compareVersions("v3", "0"), 0, "a part that doesn't start with a digit counts as 0")
        XCTAssertEqual(MsgJSON.leadingNumber("12-beta"), 12)
        XCTAssertEqual(MsgJSON.leadingNumber("007"), 7)
        XCTAssertNil(MsgJSON.leadingNumber(""))
        XCTAssertNil(MsgJSON.leadingNumber("x2"))
        XCTAssertEqual(MsgJSON.leadingNumber("2", whole: true), 2)
        XCTAssertNil(MsgJSON.leadingNumber("2x", whole: true))
        XCTAssertNil(MsgJSON.leadingNumber("+2", whole: true))
        // A number too long to be one never overflows
        XCTAssertNil(MsgJSON.leadingNumber(String(repeating: "9", count: 30), whole: true))
        XCTAssertEqual(MsgJSON.leadingNumber(String(repeating: "9", count: 30)), 999_999_999_999_999_999)
    }

    func testQuietScreensAreTheListedOnesAndAnyWithAQuietWord() {
        let settings = MsgManifestSettings()
        settings.quietScreens = ["checkout"]
        XCTAssertTrue(MsgRules.isQuiet("checkout", settings: settings))
        XCTAssertTrue(MsgRules.isQuiet("EnterPIN", settings: settings))
        XCTAssertTrue(MsgRules.isQuiet("bank_login", settings: settings))
        XCTAssertFalse(MsgRules.isQuiet("wallet", settings: settings))
        XCTAssertFalse(MsgRules.isQuiet(nil, settings: settings))
    }

    func testTheBuiltInQuietWordsAlwaysCountWhateverTheSettingsSay() throws {
        // (The settings travel unsigned: they can add a quiet word, never take one of the SDK's own away)
        for words in [[String](), ["Promo"]] {
            let manifest = try TestManifest.parsed([TestManifest.card()], extra: ["settings": ["quiet": ["screens": [], "words": words]]])
            for screen in ["Login", "enter_pin", "otp_check", "ChangePassword", "payment_methods"] {
                XCTAssertTrue(MsgRules.isQuiet(screen, settings: manifest.settings), "\(screen) with \(words)")
            }
            XCTAssertEqual(MsgRules.isQuiet("promo_hub", settings: manifest.settings), !words.isEmpty)
            XCTAssertFalse(MsgRules.isQuiet("wallet", settings: manifest.settings))
        }
        // No list at all, or one that isn't a list: the built-in words
        let bare = try TestManifest.parsed([TestManifest.card()], extra: ["settings": ["quiet": ["words": "none"]]])
        XCTAssertTrue(MsgRules.isQuiet("login", settings: bare.settings))
    }

    func testLimitsAreNeverLooserThanTheMostTheDashboardAllows() throws {
        let folder = TestFiles.folder(self)
        let loose: [String: Any] = ["settings": ["limits": ["per_day": 9_999, "per_week": 9_999, "overlays_per_session": 9_999]]]
        let manifest = try TestManifest.parsed([
            TestManifest.card(TestIds.make("iam_", "A")),
            TestManifest.card(TestIds.make("iam_", "B"), extra: ["limits": ["per_day": 9_999, "per_week": 9_999]]),
        ], extra: loose)
        XCTAssertEqual(manifest.settings.overlaysPerSession, 5)
        let a = manifest.entries[0], b = manifest.entries[1]
        let ledger = MsgLedger(file: folder.appendingPathComponent("ledger.json"))
        ledger.load()
        let now = Date()
        for index in 0..<49 { ledger.recordView(a.id, at: now.addingTimeInterval(-Double(index) * 60)) }
        XCTAssertNil(ledger.block(b, settings: manifest.settings, now: now, overlay: false), "49 today")
        ledger.recordView(a.id, at: now.addingTimeInterval(-3_600))
        // (50 a day at most, by the settings and by a message's own limits alike)
        XCTAssertEqual(ledger.block(b, settings: manifest.settings, now: now, overlay: false), "daily_limit_reached")
        let other = try TestManifest.parsed([TestManifest.card(TestIds.make("iam_", "C"))], extra: loose).entries[0]
        XCTAssertEqual(ledger.block(other, settings: manifest.settings, now: now, overlay: false), "daily_limit_reached")
        for _ in 0..<5 { ledger.recordOverlay() }
        let quiet = manifest.settings
        quiet.perDay = 0
        XCTAssertNotNil(ledger.block(other, settings: quiet, now: now, overlay: true), "a limit below the most is kept as it is")
    }

    func testTheWeeklyLimitIsNeverLooserThan200() throws {
        let folder = TestFiles.folder(self)
        let manifest = try TestManifest.parsed([TestManifest.card(TestIds.make("iam_", "A")), TestManifest.card(TestIds.make("iam_", "B"))],
                                               extra: ["settings": ["limits": ["per_day": 9_999, "per_week": 9_999, "overlays_per_session": 1]]])
        let ledger = MsgLedger(file: folder.appendingPathComponent("ledger.json"))
        ledger.load()
        let now = Date(), a = manifest.entries[0], b = manifest.entries[1]
        // 40 a day on each of five earlier days: under the day's 50, and 200 in the week
        for day in 1...5 { for index in 0..<40 { ledger.recordView(a.id, at: now.addingTimeInterval(-Double(day) * 86_400 - Double(index))) } }
        XCTAssertEqual(ledger.block(b, settings: manifest.settings, now: now, overlay: false), "weekly_limit_reached")
    }

    func testPriorityWinsThenTheMessageShownLeast() throws {
        let manifest = try TestManifest.parsed([
            TestManifest.card(TestIds.make("iam_", "A")), TestManifest.card(TestIds.make("iam_", "B")),
            TestManifest.card(TestIds.make("iam_", "L"), extra: ["priority": "low"]),
        ])
        let shown = [TestIds.make("iam_", "A"): 3, TestIds.make("iam_", "B"): 1]
        XCTAssertEqual(MsgRules.pick(manifest.entries, shown: { shown[$0] ?? 0 })?.id, TestIds.make("iam_", "B"))
        manifest.entries[2].priority = 2
        XCTAssertEqual(MsgRules.pick(manifest.entries, shown: { shown[$0] ?? 0 })?.id, TestIds.make("iam_", "L"))
        XCTAssertNil(MsgRules.pick([], shown: { _ in 0 }))
    }

    func testCarouselSlidesFollowTheirDatesGoalsAndImages() throws {
        let image = TestIds.make("ias_", "P")
        func slide(_ id: String, _ extra: [String: Any] = [:], picture: Bool = false) -> [String: Any] {
            var children: [[String: Any]] = [["id": "t" + id, "type": "text", "text": "t_body"]]
            if picture { children.append(["id": "p" + id, "type": "image", "asset_id": image, "alt": "t_alt"]) }
            var out: [String: Any] = ["id": id, "design_mode": "custom", "root": ["id": "r" + id, "type": "container", "children": children]]
            for (key, value) in extra { out[key] = value }
            return out
        }
        let layout = try MsgLayoutParser.parse(["schema_version": 1, "slides": [
            slide("a"), slide("b", ["hide_when_goal": "kyc_done"]), slide("c", ["ends_at": "2026-01-01T00:00:00Z"]), slide("d", picture: true),
        ]], format: "inline_carousel")
        let now = try XCTUnwrap(MsgJSON.date("2026-11-30T12:00:00Z"))
        let kept = try XCTUnwrap(MsgRules.slides(of: layout, now: now, goalsDone: ["kyc_done"], ready: []))
        XCTAssertEqual(kept.slides.map { $0.id }, ["a"], "goal reached, ended, image not ready")
        XCTAssertTrue(kept.assetIds.isEmpty)
        XCTAssertTrue(kept.imagesWaiting, "a slide is left out for its picture: a phone preview says so")
        let ready = try XCTUnwrap(MsgRules.slides(of: layout, now: now, goalsDone: [], ready: [image]))
        XCTAssertEqual(ready.slides.map { $0.id }, ["a", "b", "d"])
        XCTAssertEqual(ready.assetIds, [image])
        XCTAssertFalse(ready.imagesWaiting, "slides left out for a goal or a date aren't waiting for anything")
        XCTAssertFalse(layout.imagesWaiting, "the message as it was read is never changed")
        XCTAssertNil(MsgRules.slides(of: layout, now: now, goalsDone: ["kyc_done"], ready: [])?.slides.dropFirst().first)
    }

    // MARK: Limits

    func testLimitsHoldPerDayPerWeekPerMessageAndPerSession() throws {
        let folder = TestFiles.folder(self)
        let manifest = try TestManifest.parsed([
            TestManifest.card(TestIds.make("iam_", "A"), extra: ["limits": ["max_per_person": 2, "stop_after_tap": true]]),
            TestManifest.card(TestIds.make("iam_", "B")),
        ])
        let a = manifest.entries[0], b = manifest.entries[1]
        let ledger = MsgLedger(file: folder.appendingPathComponent("ledger.json"))
        ledger.load()
        let now = Date()
        XCTAssertNil(ledger.block(b, settings: manifest.settings, now: now, overlay: false))
        ledger.recordView(a.id, at: now.addingTimeInterval(-3_600))
        XCTAssertEqual(ledger.block(b, settings: manifest.settings, now: now, overlay: false), "daily_limit_reached")
        ledger.markShown(a.id)
        XCTAssertNil(ledger.block(a, settings: manifest.settings, now: now, overlay: false), "an inline message already showing stays")
        let weekly = manifest.settings
        weekly.perDay = 10
        ledger.recordView(b.id, at: now.addingTimeInterval(-3 * 86_400))
        ledger.recordView(b.id, at: now.addingTimeInterval(-4 * 86_400))
        XCTAssertEqual(ledger.block(b, settings: weekly, now: now, overlay: false), "weekly_limit_reached")
        ledger.recordView(a.id, at: now)
        XCTAssertEqual(ledger.block(a, settings: weekly, now: now, overlay: false), "limit_reached")
        ledger.recordTap(a.id)
        XCTAssertEqual(ledger.block(a, settings: weekly, now: now, overlay: false), "tapped_before")
        weekly.perWeek = 100
        ledger.recordOverlay()
        XCTAssertEqual(ledger.block(b, settings: weekly, now: now, overlay: true), "session_limit_reached")
        ledger.newSession()
        XCTAssertNil(ledger.block(b, settings: weekly, now: now, overlay: true))

        // Kept across launches
        ledger.save()
        let again = MsgLedger(file: folder.appendingPathComponent("ledger.json"))
        again.load()
        XCTAssertEqual(again.viewCount(a.id), 2)
        XCTAssertTrue(again.wasTapped(a.id))

        // "Reset limits for this device" from the dashboard
        again.reset(at: now.addingTimeInterval(1))
        XCTAssertEqual(again.viewCount(a.id), 0)
        XCTAssertFalse(again.wasTapped(a.id))
        XCTAssertNil(again.block(b, settings: manifest.settings, now: now.addingTimeInterval(2), overlay: true))
    }

    func testEachGoalMomentAndEachLinkOpenIsUsedOnce() {
        let ledger = MsgLedger(file: nil)
        let at = Date()
        XCTAssertTrue(ledger.takeGoalMoment("m", at: at))
        XCTAssertFalse(ledger.takeGoalMoment("m", at: at))
        XCTAssertTrue(ledger.takeGoalMoment("m", at: at.addingTimeInterval(10)), "a later moment triggers again")
        XCTAssertTrue(ledger.takeArrival("click1"))
        XCTAssertFalse(ledger.takeArrival("click1"))
        XCTAssertTrue(ledger.takeArrival("click2"))
    }
}
