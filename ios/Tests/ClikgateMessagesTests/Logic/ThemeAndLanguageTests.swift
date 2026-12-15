import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Match my app styles from the app's theme, the weight rule, and which language version a person sees.
final class ThemeAndLanguageTests: XCTestCase {
    // MARK: Theme

    func testTheDefaultThemeLaysOutExactlyAsThePreviewServiceDoes() throws {
        // The neutral palette is the reference renderer's, so every conformance case comes out box for box the same
        let ours = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: MsgThemeStyles(theme: MsgTheme()))
        let reference = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())
        let cases = try XCTUnwrap((TestFiles.json("layout_conformance.json") as? [String: Any])?["cases"] as? [[String: Any]])
        var compared = 0
        for item in cases {
            // (A Question or a Reveal is laid out by its add-on, with the same theme)
            MsgBlockHost.installed = item["state"] == nil ? nil : AddOn.shared
            defer { MsgBlockHost.installed = nil }
            let layout = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
            for dark in [false, true] {
                var env = MsgLayoutEnvironment(width: 360)
                env.texts = item["texts"] as? [String: String] ?? [:]
                env.isDark = dark
                env.now = MsgJSON.date(item["clock"] as? String ?? "") ?? Date()
                for (asset, size) in item["images"] as? [String: [Int]] ?? [:] { env.imageSizes[asset] = MsgPixelSize(width: size[0], height: size[1]) }
                let a = try ours.layout(layout, env: env, deadline: .none), b = try reference.layout(layout, env: env, deadline: .none)
                for (x, y) in zip(a.flatMap { $0.boxes }, b.flatMap { $0.boxes }) {
                    compared += 1
                    XCTAssertEqual([x.x, x.y, x.w, x.h], [y.x, y.y, y.w, y.h])
                    XCTAssertEqual(x.style.color, y.style.color)
                    XCTAssertEqual(x.style.fontWeight, y.style.fontWeight)
                }
            }
        }
        XCTAssertGreaterThan(compared, 100)
    }

    func testTheAppsColoursReplaceTheirTokensAndBrandColoursServeDarkModeToo() throws {
        var theme = MsgTheme()
        let brand = try XCTUnwrap(MsgColor(hex: "#7C3AED")), paper = try XCTUnwrap(MsgColor(hex: "#FAF7F0"))
        theme.set("primary", light: brand, dark: nil)
        theme.set("surface", light: paper, dark: nil)
        theme.set("unknown_token", light: brand, dark: nil)
        XCTAssertEqual(theme.color("primary", isDark: false), brand)
        XCTAssertEqual(theme.color("primary", isDark: true), brand, "a brand colour given once is used in dark mode")
        XCTAssertEqual(theme.color("surface", isDark: false), paper)
        XCTAssertEqual(theme.color("surface", isDark: true).hex, "#1F2937", "surfaces keep a dark default")
        theme.cornerRadius = 20
        let button = MsgBlock(id: "b", kind: .button)
        let style = try MsgThemeStyles(theme: theme).style(for: button, mode: .matchApp, isRoot: false, isDark: false)
        XCTAssertEqual(style.background.flatMap { if case .color(let c) = $0 { return c } else { return nil } }, brand)
        XCTAssertEqual(style.cornerRadius, 20)
    }

    func testALightOnlyPrimaryTakesTheTextOnItIntoDarkMode() throws {
        // The contrast ratio of two opaque colours (WCAG 2)
        func ratio(_ a: MsgColor, _ b: MsgColor) -> Double {
            func luminance(_ c: MsgColor) -> Double {
                func channel(_ v: UInt8) -> Double {
                    let x = Double(v) / 255
                    return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
            }
            let la = luminance(a), lb = luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        let green = try XCTUnwrap(MsgColor(hex: "#0A7D4F")), darkDefault = try XCTUnwrap(MsgColor(hex: "#0B1220"))
        // The primary alone: dark mode has it, with the light (neutral) on_primary, never the dark default
        var theme = MsgTheme()
        theme.set("primary", light: green, dark: nil)
        XCTAssertEqual(theme.color("on_primary", isDark: true).hex, "#FFFFFF")
        XCTAssertGreaterThanOrEqual(ratio(theme.color("primary", isDark: true), theme.color("on_primary", isDark: true)), 4.5)
        XCTAssertLessThan(ratio(green, darkDefault), 4.5, "what the dark default gave")
        // The app's own on_primary carries the same way, in either order
        let yellow = try XCTUnwrap(MsgColor(hex: "#FFD54F")), ink = try XCTUnwrap(MsgColor(hex: "#1A1A1A"))
        theme = MsgTheme()
        theme.set("on_primary", light: ink, dark: nil)
        theme.set("primary", light: yellow, dark: nil)
        XCTAssertEqual(theme.color("on_primary", isDark: true), ink)
        theme = MsgTheme()
        theme.set("primary", light: yellow, dark: nil)
        theme.set("on_primary", light: ink, dark: nil)
        XCTAssertEqual(theme.color("on_primary", isDark: true), ink)
        // A dark primary of its own keeps the dark on_primary made for it, unless that is given too
        let mint = try XCTUnwrap(MsgColor(hex: "#6EE7B7")), pale = try XCTUnwrap(MsgColor(hex: "#F0FFF4"))
        theme = MsgTheme()
        theme.set("primary", light: green, dark: nil)
        theme.set("primary", light: nil, dark: mint)
        XCTAssertEqual(theme.color("on_primary", isDark: true), darkDefault)
        XCTAssertGreaterThanOrEqual(ratio(mint, darkDefault), 4.5)
        theme = MsgTheme()
        theme.set("primary", light: green, dark: nil)
        theme.set("on_primary", light: nil, dark: pale)
        XCTAssertEqual(theme.color("on_primary", isDark: true), pale)
        // No primary: the neutral defaults stay, and light mode is never touched
        theme = MsgTheme()
        theme.set("text", light: ink, dark: nil)
        XCTAssertEqual(theme.color("on_primary", isDark: true), darkDefault)
        XCTAssertEqual(theme.color("on_primary", isDark: false).hex, "#FFFFFF")
    }

    func testTheTextOnABadgeOrAButtonInDarkModeIsTheOneThatReadsOnWhatItSitsOn() throws {
        func ratio(_ a: MsgColor, _ b: MsgColor) -> Double {
            func luminance(_ c: MsgColor) -> Double {
                func channel(_ v: UInt8) -> Double {
                    let x = Double(v) / 255
                    return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * channel(c.red) + 0.7152 * channel(c.green) + 0.0722 * channel(c.blue)
            }
            let la = luminance(a), lb = luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        /// The fill and the text of a block of `kind`, as Match my app draws it.
        func drawn(_ theme: MsgTheme, _ kind: MsgBlockKind, dark: Bool) throws -> (fill: MsgColor, text: MsgColor) {
            let style = try MsgThemeStyles(theme: theme).style(for: MsgBlock(id: "b", kind: kind), mode: .matchApp, isRoot: false, isDark: dark)
            let fill: MsgColor? = style.background.flatMap { if case .color(let c) = $0 { return c } else { return nil } }
            return (try XCTUnwrap(fill), try XCTUnwrap(style.color))
        }
        let green = try XCTUnwrap(MsgColor(hex: "#0A7D4F")), white = try XCTUnwrap(MsgColor(hex: "#FFFFFF"))
        // An app that gives its primary alone: a badge sits on the accent, which keeps its dark default
        var theme = MsgTheme()
        theme.set("primary", light: green, dark: nil)
        var badge = try drawn(theme, .badge, dark: true)
        XCTAssertEqual(badge.fill.hex, "#FBBF24")
        XCTAssertEqual(badge.text.hex, "#0B1220", "not the white that reads on the primary")
        XCTAssertGreaterThanOrEqual(ratio(badge.fill, badge.text), 4.5)
        var button = try drawn(theme, .button, dark: true)
        XCTAssertEqual(button.fill, green)
        XCTAssertEqual(button.text, white)
        XCTAssertGreaterThanOrEqual(ratio(button.fill, button.text), 4.5)
        // A primary with a dark version that is still a dark colour, and the app's plain white on it
        let navy = try XCTUnwrap(MsgColor(hex: "#1E3A8A")), blue = try XCTUnwrap(MsgColor(hex: "#1E40AF"))
        theme = MsgTheme()
        theme.set("primary", light: navy, dark: blue)
        theme.set("on_primary", light: white, dark: nil)
        button = try drawn(theme, .button, dark: true)
        XCTAssertEqual(button.fill, blue)
        XCTAssertEqual(button.text, white, "not the dark default, which can't be read on it")
        XCTAssertGreaterThanOrEqual(ratio(button.fill, button.text), 4.5)
        // A pale dark primary takes the dark default
        let mint = try XCTUnwrap(MsgColor(hex: "#6EE7B7"))
        theme = MsgTheme()
        theme.set("primary", light: green, dark: mint)
        button = try drawn(theme, .button, dark: true)
        XCTAssertEqual(button.text.hex, "#0B1220")
        // The app's own on_primary for dark mode is used as given, on a badge too
        let pale = try XCTUnwrap(MsgColor(hex: "#F0FFF4"))
        theme.set("on_primary", light: nil, dark: pale)
        XCTAssertEqual(try drawn(theme, .button, dark: true).text, pale)
        XCTAssertEqual(try drawn(theme, .badge, dark: true).text, pale)
        // Light mode is the app's on_primary, whatever it sits on
        theme = MsgTheme()
        theme.set("primary", light: green, dark: nil)
        badge = try drawn(theme, .badge, dark: false)
        XCTAssertEqual(badge.text, white)
        XCTAssertEqual(try drawn(theme, .button, dark: false).text, white)
        // Untouched: the neutral defaults in dark mode
        XCTAssertEqual(try drawn(MsgTheme(), .badge, dark: true).text.hex, "#0B1220")
        XCTAssertEqual(try drawn(MsgTheme(), .button, dark: true).text.hex, "#0B1220")
    }

    func testWeightsResolveToOnesTheAppHasWithThePublishedRule() {
        let have = [300, 400, 700]
        XCTAssertEqual(MsgTheme.resolveWeight(700, available: have), 700)
        XCTAssertEqual(MsgTheme.resolveWeight(600, available: have), 700, "above 500: the next heavier")
        XCTAssertEqual(MsgTheme.resolveWeight(800, available: have), 700, "then the next lighter")
        XCTAssertEqual(MsgTheme.resolveWeight(200, available: have), 300, "below 400 with none lighter: the next heavier")
        XCTAssertEqual(MsgTheme.resolveWeight(350, available: [100, 400]), 100, "below 400: the next lighter first")
        XCTAssertEqual(MsgTheme.resolveWeight(500, available: have), 400, "in between: the closest")
        XCTAssertEqual(MsgTheme.resolveWeight(600, available: []), 600, "the system font has every weight")
        var theme = MsgTheme()
        theme.fontFamily = "Inter"
        theme.weights = [400, 700]
        let heading = MsgBlock(id: "h", kind: .heading)
        heading.style.fontWeight = 600
        XCTAssertEqual(try MsgThemeStyles(theme: theme).style(for: heading, mode: .custom, isRoot: false, isDark: false).fontWeight, 700)
    }

    // MARK: Languages

    func testCodesAreNormalisedAndRightToLeftIsKnown() {
        XCTAssertEqual(MsgLanguages.normalize("en_ng"), "en-NG")
        XCTAssertEqual(MsgLanguages.normalize("zh-hant-tw"), "zh-Hant-TW")
        XCTAssertEqual(MsgLanguages.normalize("PCM"), "pcm")
        XCTAssertNil(MsgLanguages.normalize("english!"))
        XCTAssertNil(MsgLanguages.normalize(""))
        XCTAssertTrue(MsgLanguages.isRTL("ar-EG"))
        XCTAssertTrue(MsgLanguages.isRTL("ur"))
        XCTAssertFalse(MsgLanguages.isRTL("yo"))
    }

    private func choose(_ app: String, _ have: [String], message: String? = "en", org: String? = "en", hide: Bool = false,
                        pidgin: Bool = false) -> MsgLanguages.Choice? {
        MsgLanguages.choose(app: app, available: have, messageDefault: message, orgDefault: org, hideIfUntranslated: hide,
                            pidginFallsBackToEnglish: pidgin)
    }

    func testTheFallbackOrderIsExactThenBaseThenTheMessagesThenTheOrganisations() {
        XCTAssertEqual(choose("en-NG", ["en", "en-NG"])?.key, "en-NG")
        XCTAssertEqual(choose("yo-NG", ["en", "yo"]), MsgLanguages.Choice(key: "yo", usedFallback: false))
        XCTAssertEqual(choose("ha", ["en", "fr"], message: "fr"), MsgLanguages.Choice(key: "fr", usedFallback: true))
        XCTAssertEqual(choose("ha", ["en", "ig"], message: "yo", org: "ig")?.key, "ig")
        XCTAssertNil(choose("ha", ["fr"], message: "yo", org: "ig"), "no version and no fallback: not shown")
        XCTAssertNil(choose("ha", ["en"], hide: true), "\"Don't show if not translated\"")
        XCTAssertEqual(choose("ha", ["en", "ha"], hide: true)?.key, "ha")
    }

    func testPidginNeverFallsBackToEnglishUnlessTheMessageSaysSo() {
        XCTAssertNil(choose("pcm", ["en"]))
        XCTAssertEqual(choose("pcm", ["en"], pidgin: true)?.key, "en")
        XCTAssertEqual(choose("pcm", ["en", "yo"], message: "yo")?.key, "yo", "another fallback still applies")
        XCTAssertEqual(choose("pcm", ["en", "pcm"])?.key, "pcm")
    }

    func testPlaceholdersAreFilledFromValuesThenFallbacksAndNothingElseIsTouched() throws {
        let text = "Hi {first_name_of_referrer}, your {campaign_name} offer {not_a_placeholder} {reward_amount"
        // The person's values that have their placeholder's shape, then the message's own signed words
        let values = MsgActionSafety.values(MsgActionSafety.accepted(["campaign_name": "Black Friday", "first_name_of_referrer": ""]),
                                            fallbacks: ["first_name_of_referrer": ["en": "friend"], "campaign_name": ["en": "our"]], language: "en",
                                            other: "en", goals: [], done: [])
        XCTAssertEqual(try MsgActionSafety.fill(text, values: values, encode: false),
                       "Hi friend, your \u{2068}Black Friday\u{2069} offer {not_a_placeholder} {reward_amount",
                       "a value that came with delivery is a piece of its own; the message's own words go in as they are")
        // Neither a value nor words to fall back on: the text can't be made, and its message isn't shown
        XCTAssertThrowsError(try MsgActionSafety.fill(text, values: ["campaign_name": "Black Friday"], encode: false)) { XCTAssertTrue($0 is MsgNoValue) }
        XCTAssertThrowsError(try MsgActionSafety.fill("{campaign_name}", values: ["campaign_name": ""], encode: false)) { XCTAssertTrue($0 is MsgNoValue) }
        // Words without a placeholder need nothing
        XCTAssertEqual(try MsgActionSafety.fill("Save {more} today", values: [:], encode: false), "Save {more} today")

        // One pass from the start: a placeholder is `{`, a name and `}`, written exactly so, and what was put in
        // is never looked at again
        let filled = ["reward_amount": "{campaign_name}", "campaign_name": "our {reward_amount} sale", "first_name_of_referrer": "Ada"]
        func fill(_ text: String) throws -> String { try MsgActionSafety.fill(text, values: filled, encode: false) }
        XCTAssertEqual(try fill("{reward_amount} and {campaign_name}"), "{campaign_name} and our {reward_amount} sale")
        XCTAssertEqual(try fill("{{reward_amount}}"), "{{campaign_name}}", "the placeholder inside the braces is one")
        XCTAssertEqual(try fill("{ {first_name_of_referrer} }{"), "{ Ada }{")
        XCTAssertEqual(try fill("{first_name_of_referrer}\u{301} {first_name_of_referrer"), "Ada\u{301} {first_name_of_referrer", "by code points")
        for same in ["{Name}", "{}", "{first_name_of_referrer }", "{ first_name_of_referrer}", "{FIRST_NAME_OF_REFERRER}", "{first_name_of_referrer",
                     "first_name_of_referrer}", "{first_name_of_referrer campaign_name}", "}{", "{unknown_name} {\u{20A6}amount}"] {
            XCTAssertEqual(try fill(same), same, same)
        }
        // In an address a value is one piece already: percent-encoded, without the marks that set it apart in a text
        let apart = ["campaign_name": "\u{2068}Black Friday\u{2069}"]
        XCTAssertEqual(try MsgActionSafety.fill("/sale?name={campaign_name}", values: apart, encode: true), "/sale?name=Black%20Friday")
        XCTAssertEqual(try MsgActionSafety.fill("{campaign_name}!", values: apart, encode: false), "\u{2068}Black Friday\u{2069}!")
    }

    func testTranslationKeysUseTheAppsWordsOrTheTypedTextAndMissingTextIsAReason() throws {
        let layout = try MsgLayoutParser.parse([
            "schema_version": 1,
            "root": ["id": "r", "type": "container", "children": [
                ["id": "h", "type": "heading", "text": "t_title", "translation_key": "wallet.fund_now"],
                ["id": "b", "type": "text", "text": "t_body"],
                ["id": "i", "type": "image", "asset_id": TestIds.make("ias_"), "alt": "t_alt"],
                ["id": "p", "type": "progress", "goal_keys": ["kyc"], "label": "t_caption"],
            ]],
        ], format: "inline_card")
        // The app's own string files: a bundle with one language folder
        let folder = TestFiles.folder(self)
        let lproj = folder.appendingPathComponent("pcm.lproj")
        try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
        try Data("\"wallet.fund_now\" = \"Fund am now\";".utf8).write(to: lproj.appendingPathComponent("Localizable.strings"))
        let bundle = try XCTUnwrap(Bundle(path: folder.path))
        let own = try MsgLanguages.texts(for: layout, words: ["t_title": "Fund", "t_body": "In {campaign_name}"], values: ["campaign_name": "Sallah"],
                                         language: "pcm", bundle: bundle)
        XCTAssertEqual(own["t_title"], "Fund am now")
        XCTAssertEqual(own["t_body"], "In Sallah")
        XCTAssertNil(own["t_alt"], "a missing description isn't a reason by itself")
        XCTAssertNil(own["t_caption"], "nor a caption without words: it is an empty caption")
        let typed = try MsgLanguages.texts(for: layout, words: ["t_title": "Fund", "t_body": "x"], values: [:], language: "yo", bundle: bundle)
        XCTAssertEqual(typed["t_title"], "Fund")
        XCTAssertThrowsError(try MsgLanguages.texts(for: layout, words: ["t_title": "Fund"], values: [:], language: nil)) {
            XCTAssertEqual($0 as? MsgSkipReason, .textMissing)
        }
        // A placeholder with no value keeps the whole message from showing; words that are final already are left alone
        XCTAssertThrowsError(try MsgLanguages.texts(for: layout, words: ["t_title": "Fund", "t_body": "In {campaign_name}"], values: [:], language: nil)) {
            XCTAssertTrue($0 is MsgNoValue)
        }
        XCTAssertEqual(try MsgLanguages.texts(for: layout, words: ["t_title": "Fund", "t_body": "In {campaign_name}"], values: nil, language: nil)["t_body"],
                       "In {campaign_name}")
    }
}
