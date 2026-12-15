import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class LayoutParserTests: XCTestCase {
    private let image = TestIds.make("ias_", "I")

    private func block(_ id: String, _ type: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["id": id, "type": type]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func content(_ children: [[String: Any]], mode: String = "custom", extra: [String: Any] = [:], rootStyle: [String: Any]? = nil,
                         direction: String? = nil) -> [String: Any] {
        var root = block("root", "container", ["children": children])
        if let style = rootStyle { root["style"] = style }
        if let direction = direction { root["direction"] = direction }
        var out: [String: Any] = ["schema_version": 1, "design_mode": mode, "root": root]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func reason(_ content: Any?, format: String = "inline_card", file: StaticString = #filePath, line: UInt = #line) -> MsgSkipReason? {
        do {
            _ = try MsgLayoutParser.parse(content, format: format)
            XCTFail("parsed", file: file, line: line)
            return nil
        } catch {
            return error as? MsgSkipReason
        }
    }

    private var button: [String: Any] { block("go", "button", ["text": "t_go", "action": ["type": "close"]]) }

    // MARK: What parses

    func testAWholeLayoutParsesWithItsFacts() throws {
        let layout = try MsgLayoutParser.parse(content([
            block("h", "heading", ["text": "t_title", "translation_key": "wallet.fund_now", "style": ["font_size": 24, "color": "#112233"]]),
            block("pic", "image", ["asset_id": image, "alt": "t_alt", "fit": "contain", "aspect": 2]),
            block("row", "container", ["direction": "horizontal", "children": [
                block("tag", "badge", ["text": "t_tag"]), block("ic", "icon", ["name": "gift"]), block("sp", "spacer", ["size": "large"]),
                block("dv", "divider"),
            ]]),
            block("cd", "countdown", ["to": "2030-01-01T10:00:00Z", "label": "t_ends", "on_end": "show_zero"]),
            block("pg", "progress", ["goal_keys": ["kyc", "fund"], "label": "t_steps"]),
            block("go", "button", ["text": "t_go", "variant": "secondary", "action": ["type": "deep_link", "path": "/wallet"]]),
        ], extra: ["text_overflow": "shrink", "tap_action": ["type": "close"], "dark": ["mode": "same"]]), format: "inline_card")
        XCTAssertEqual(layout.format, .inlineCard)
        XCTAssertEqual(layout.mode, .custom)
        XCTAssertTrue(layout.shrinksText)
        XCTAssertNil(layout.darkRoot)
        XCTAssertEqual(layout.root?.children.count, 6)
        XCTAssertEqual(layout.textIds, ["t_title", "t_tag", "t_ends", "t_steps", "t_go"])
        XCTAssertEqual(layout.altTextIds, ["t_alt"])
        XCTAssertEqual(layout.assetIds, [image])
        XCTAssertEqual(layout.goalKeys, ["kyc", "fund"])
        XCTAssertEqual(layout.progressKeys, ["kyc", "fund"], "what its progress block counts")
        XCTAssertEqual(layout.actions.map { $0.type }.sorted(), ["close", "deep_link"])
        XCTAssertEqual(layout.root?.children.first?.style.fontSize, 24)
        XCTAssertEqual(layout.root?.children.first?.style.color, .exact(MsgColor(red: 0x11, green: 0x22, blue: 0x33)))
        XCTAssertEqual(layout.root?.children.first?.translationKey, "wallet.fund_now")
        XCTAssertEqual(layout.root?.children[3].hidesAtEnd, false)
    }

    func testDefaultsPerFormat() throws {
        let plain = content([button], mode: "match_app")
        XCTAssertEqual(try MsgLayoutParser.parse(plain, format: "bottom_sheet").dismiss, MsgDismissRules(closeButton: true, tapOutside: true, swipe: true))
        XCTAssertEqual(try MsgLayoutParser.parse(plain, format: "dialog").dismiss, MsgDismissRules(closeButton: true, tapOutside: true, swipe: false))
        XCTAssertEqual(try MsgLayoutParser.parse(plain, format: "full_screen").dismiss, MsgDismissRules(closeButton: true, tapOutside: false, swipe: false))
        var quiet = plain
        quiet["dismiss"] = ["close_button": false, "tap_outside": false]
        XCTAssertEqual(try MsgLayoutParser.parse(quiet, format: "dialog").dismiss, MsgDismissRules(closeButton: false, tapOutside: false, swipe: false))
        // A full-screen message always has a close button, whatever the layout says
        XCTAssertTrue(try MsgLayoutParser.parse(quiet, format: "full_screen").dismiss.closeButton)
        var bare = plain
        bare["design_mode"] = nil
        XCTAssertEqual(try MsgLayoutParser.parse(bare, format: "inline_banner").mode, .matchApp)
    }

    func testAShadowsSpreadIsReadAndKeptWithinItsLimits() throws {
        func shadow(_ spread: Any) -> [String: Any] {
            content([button], rootStyle: ["shadow": ["x": 0, "y": 4, "blur": 12, "spread": spread, "color": "#00000040"]])
        }
        XCTAssertEqual(try MsgLayoutParser.parse(shadow(6), format: "dialog").root?.style.shadow?.spread, 6)
        XCTAssertEqual(try MsgLayoutParser.parse(shadow(-50), format: "dialog").root?.style.shadow?.spread, -50)
        XCTAssertEqual(try MsgLayoutParser.parse(shadow(50), format: "dialog").root?.style.shadow?.spread, 50)
        XCTAssertEqual(reason(shadow(50.5)), .invalidLayout, "a value a known style can't have")
        XCTAssertEqual(reason(shadow(-51)), .invalidLayout)
        XCTAssertEqual(reason(shadow("wide")), .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["shadow": ["blur": 4, "inset": true]])), .unknownStyle, "a closed object")
        XCTAssertEqual(reason(content([button], mode: "match_app", rootStyle: ["shadow": ["spread": 2]])), .unknownStyle, "Custom design only")
    }

    func testAGradientIsTopToBottomWithEvenStopsUnlessTheDesignSaysOtherwise() throws {
        func gradient(_ spec: [String: Any]) throws -> MsgGradient {
            let layout = try MsgLayoutParser.parse(content([button], rootStyle: ["background": ["gradient": spec]]), format: "dialog")
            guard case .gradient(let gradient)? = layout.root?.style.background else { throw MsgSkipReason.invalidLayout }
            return gradient
        }
        let plain = try gradient(["stops": [["color": "#FF0000"], ["color": "#00FF00"], ["color": "#0000FF"]]])
        XCTAssertEqual(plain.angle, 180, "top to bottom, as CSS draws a gradient without an angle")
        XCTAssertEqual(plain.stops.map { $0.at }, [0, 0.5, 1], "stops without a place are spread evenly")
        XCTAssertEqual(plain.stops.map { $0.color.hex }, ["#FF0000", "#00FF00", "#0000FF"])
        XCTAssertEqual(try gradient(["angle": 360, "stops": [["color": "#FF0000"], ["color": "#00FF00"]]]).angle, 0, "a full turn is no turn")
        XCTAssertEqual(try gradient(["angle": 0, "stops": [["color": "#FF0000"], ["color": "#00FF00"]]]).angle, 0)
        // Stops come out in the order of their places, whatever order the design lists them in
        let mixed = try gradient(["angle": 90, "stops": [["color": "#FF0000", "at": 0.8], ["color": "#00FF00", "at": 0.1], ["color": "#0000FF"]]])
        XCTAssertEqual(mixed.stops.map { $0.at }, [0.1, 0.8, 1])
        XCTAssertEqual(mixed.stops.map { $0.color.hex }, ["#00FF00", "#FF0000", "#0000FF"])
    }

    func testADarkDesignAndStylesOfEveryKind() throws {
        var custom = content([block("t", "text", ["text": "t_a"])], rootStyle: [
            "background": ["gradient": ["angle": 135, "stops": [["color": "#FF0000", "at": 0], ["color": "#0000FF80", "at": 1]]]],
            "padding": [8, 12, 16, 20], "spacing": 6, "corner_radius": 14, "border": ["width": 2, "color": "#000000"],
            "shadow": ["x": 0, "y": 4, "blur": 12, "color": "#00000040"], "opacity": 0.9,
        ])
        custom["dark"] = ["mode": "custom", "root": block("droot", "container", ["children": [block("dt", "text", ["text": "t_a"])],
                                                                                    "style": ["background": ["image": image]]])]
        let layout = try MsgLayoutParser.parse(custom, format: "dialog")
        XCTAssertEqual(layout.darkRoot?.id, "droot")
        XCTAssertEqual(layout.darkRoot?.style.background, .image(assetId: image))
        XCTAssertEqual(layout.assetIds, [image])
        let style = try XCTUnwrap(layout.root?.style)
        XCTAssertEqual(style.padding, MsgEdges(top: 8, right: 12, bottom: 16, left: 20))
        XCTAssertEqual(style.borderWidth, 2)
        XCTAssertEqual(style.shadow?.blur, 12)
        XCTAssertEqual(style.shadow?.spread, 0, "no spread unless the design sets one")
        guard case .gradient(let gradient)? = style.background else { return XCTFail("no gradient") }
        XCTAssertEqual(gradient.angle, 135)
        XCTAssertEqual(gradient.stops.last?.color.alpha, 0x80)
        XCTAssertEqual(try MsgLayoutParser.parse(content([button], rootStyle: ["padding": 8]), format: "dialog").root?.style.padding, MsgEdges(all: 8))
        XCTAssertEqual(try MsgLayoutParser.parse(content([button], rootStyle: ["padding": [4, 9]]), format: "dialog").root?.style.padding,
                       MsgEdges(top: 4, right: 9, bottom: 4, left: 9))
    }

    func testACarouselParsesWithItsSlidesAndSettings() throws {
        func slide(_ id: String, _ mode: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            var out: [String: Any] = ["id": id, "design_mode": mode, "root": block("r\(id)", "container", ["children": [block("t\(id)", "text", ["text": "t_\(id)"])]])]
            for (key, value) in extra { out[key] = value }
            return out
        }
        let carousel: [String: Any] = ["schema_version": 1, "slides": [
            slide("a", "match_app", ["layout": "banner", "tap_action": ["type": "close"], "hide_when_goal": "kyc", "starts_at": "2026-12-01T00:00:00Z"]),
            slide("b", "custom", ["background": "#101010", "ends_at": "2026-12-31T22:59:59Z"]),
        ], "carousel": ["slide_size": "peek", "interval_seconds": 8, "indicator": "counter"]]
        let layout = try MsgLayoutParser.parse(carousel, format: "inline_carousel")
        XCTAssertEqual(layout.slides.map { $0.id }, ["a", "b"])
        XCTAssertEqual(layout.slides[0].isCard, false)
        XCTAssertEqual(layout.slides[0].hideWhenGoal, "kyc")
        XCTAssertNotNil(layout.slides[0].startsAt)
        XCTAssertEqual(layout.slides[1].background, MsgColor(red: 0x10, green: 0x10, blue: 0x10))
        XCTAssertEqual(layout.carousel, MsgCarouselSettings(slideSize: .peek, movement: .auto, intervalSeconds: 8, loop: true, indicator: .counter, order: .fixed))
        XCTAssertEqual(layout.goalKeys, ["kyc"])
        XCTAssertEqual(layout.progressKeys, [], "a slide that hides at a goal counts no progress")
        // Swipe-only carousels don't loop unless the layout says so
        var manual = carousel
        manual["carousel"] = ["movement": "swipe"]
        XCTAssertEqual(try MsgLayoutParser.parse(manual, format: "inline_carousel").carousel?.loop, false)
        manual["carousel"] = ["movement": "swipe", "loop": true]
        XCTAssertEqual(try MsgLayoutParser.parse(manual, format: "inline_carousel").carousel?.loop, true)
        // A date has one stored form: UTC, whole seconds
        // (In 20 characters too: a space for `T`, no `Z`, a lower-case `z`, a one-digit hour, a stray character)
        for date in ["2026-12-31T23:59:59+01:00", "2026-12-31T22:59:59.5Z", "2026-12-31", "2026-12-31 22:59:59Z", "2026-12-31T22:59:590",
                     "2026-12-31T22:59:59z", "2026-12-31T2:59:59ZZ", "2026-12-31T22:59:5Z ", "2026-12-31t22:59:59Z"] {
            var other = carousel
            other["slides"] = [slide("a", "custom", ["ends_at": date]), slide("b", "custom")]
            XCTAssertEqual(reason(other, format: "inline_carousel"), .invalidLayout, date)
        }
    }

    func testTheRulesOfTheSharedLimits() throws {
        func text(_ style: [String: Any]) -> [String: Any] { block("t", "text", ["text": "t_a", "style": style]) }
        func placed(_ position: [String: Any]) -> [String: Any] { content([text(["position": position])], direction: "layered") }
        // Sizes from 1; whole numbers by value
        XCTAssertEqual(reason(content([text(["width": 0])])), .invalidLayout)
        XCTAssertEqual(reason(content([text(["height": 0.5])])), .invalidLayout)
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([text(["width": 1, "height": 1, "font_weight": 700.0])]), format: "dialog"))
        XCTAssertEqual(reason(content([text(["font_weight": 650])])), .invalidLayout)
        // A layer ends inside the frame: 360 across, 4,000 down; without `w`, it starts before 360
        XCTAssertNoThrow(try MsgLayoutParser.parse(placed(["x": 300, "w": 60, "y": 3_990, "h": 10, "z": 2.0]), format: "dialog"))
        XCTAssertEqual(reason(placed(["x": 300, "w": 61])), .invalidLayout)
        XCTAssertEqual(reason(placed(["y": 3_990, "h": 11])), .invalidLayout)
        XCTAssertNoThrow(try MsgLayoutParser.parse(placed(["x": 359.5]), format: "dialog"))
        XCTAssertEqual(reason(placed(["x": 360])), .invalidLayout)
        // Letters never overlap: at least −0.1 × the block's font size (its own, else its kind's)
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([text(["font_size": 20, "letter_spacing": -2])]), format: "dialog"))
        XCTAssertEqual(reason(content([text(["font_size": 20, "letter_spacing": -2.01])])), .invalidLayout)
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([block("h", "heading", ["text": "t_a", "style": ["letter_spacing": -2.2]])]), format: "dialog"))
        XCTAssertEqual(reason(content([block("h", "heading", ["text": "t_a", "style": ["letter_spacing": -2.3]])])), .invalidLayout)
        // Each goal once
        XCTAssertEqual(reason(content([block("p", "progress", ["goal_keys": ["a", "a"]])])), .invalidLayout)
    }

    func testABlockTakesOnlyTheStyleKeysItReads() throws {
        func parses(_ children: [[String: Any]], mode: String = "custom", rootStyle: [String: Any]? = nil, direction: String? = nil) -> Bool {
            (try? MsgLayoutParser.parse(content(children, mode: mode, rootStyle: rootStyle, direction: direction), format: "dialog")) != nil
        }
        let picture = block("i", "image", ["asset_id": image, "alt": "t_alt"])
        // Custom design
        XCTAssertTrue(parses([button], rootStyle: ["padding": 4, "spacing": 4, "justify": "between"], direction: "horizontal"))
        XCTAssertFalse(parses([button], rootStyle: ["justify": "center"]), "justify is for rows")
        XCTAssertFalse(parses([button], rootStyle: ["padding": 4], direction: "layered"))
        XCTAssertFalse(parses([button], rootStyle: ["spacing": 4], direction: "layered"))
        XCTAssertTrue(parses([button], rootStyle: ["opacity": 0.5, "corner": "pill"], direction: "layered"))
        XCTAssertFalse(parses([block("t", "text", ["text": "t_a", "style": ["emphasis": "high"]])]))
        XCTAssertFalse(parses([block("t", "text", ["text": "t_a", "style": ["size": "large"]])]))
        XCTAssertTrue(parses([block("ic", "icon", ["name": "gift", "style": ["size": "large", "color": "#FF0000"]])]))
        XCTAssertFalse(parses([block("ic", "icon", ["name": "gift", "style": ["font_size": 20]])]))
        XCTAssertFalse(parses([block("i", "image", ["asset_id": image, "alt": "t_alt", "style": ["padding": 4]])]))
        XCTAssertTrue(parses([block("i", "image", ["asset_id": image, "alt": "t_alt", "style": ["height": 40, "corner_radius": 4]])]))
        XCTAssertFalse(parses([block("s", "spacer", ["style": ["height": 20]])]))
        XCTAssertFalse(parses([block("c", "countdown", ["to": "2026-12-24T00:00:00Z", "style": ["height": 20]])]))
        XCTAssertTrue(parses([block("c", "countdown", ["to": "2026-12-24T00:00:00Z", "style": ["font_size": 20, "width": 100]])]))
        XCTAssertFalse(parses([block("p", "progress", ["goal_keys": ["a"], "style": ["padding": 2]])]))
        // Match my app
        XCTAssertTrue(parses([button], mode: "match_app", rootStyle: ["justify": "end", "size": "small"], direction: "horizontal"))
        XCTAssertFalse(parses([block("b", "badge", ["text": "t_a", "style": ["emphasis": "high"]])], mode: "match_app"))
        XCTAssertFalse(parses([picture], mode: "match_app", rootStyle: ["color": "text"]))
        XCTAssertFalse(parses([block("s", "spacer", ["style": ["align": "center"]])], mode: "match_app"))
        XCTAssertTrue(parses([block("d", "divider", ["style": ["align": "center", "corner": "square"]])], mode: "match_app"))
    }

    // MARK: What is skipped, and why

    func testANewerSchemaVersionIsSkipped() {
        var newer = content([button])
        newer["schema_version"] = 3
        XCTAssertEqual(reason(newer), .schemaVersionUnsupported)
        newer["schema_version"] = "1"
        XCTAssertEqual(reason(newer), .invalidLayout)
        newer["schema_version"] = nil
        XCTAssertEqual(reason(newer), .invalidLayout)
    }

    func testThingsThatAreNotALayout() {
        for value: Any? in [nil, "text", 5, [1, 2], NSNull()] { XCTAssertEqual(reason(value), .invalidLayout) }
        XCTAssertEqual(reason(content([button]), format: "popup"), .invalidLayout)
        XCTAssertEqual(reason(["schema_version": 1]), .invalidLayout)
        XCTAssertEqual(reason(["schema_version": 1, "root": block("root", "text", ["text": "t"])]), .invalidLayout)
        XCTAssertEqual(reason(content([])), .invalidLayout)
        XCTAssertEqual(reason(content([button], mode: "neon")), .invalidLayout)
    }

    func testUnknownBlocksFieldsStylesIconsAndActions() {
        XCTAssertEqual(reason(content([block("v", "video", ["src": "x"])])), .unknownBlock)
        XCTAssertEqual(reason(content([button], extra: ["script": "alert(1)"])), .unknownField)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "html": "<b>x</b>"])])), .unknownField)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["blink": true]])])), .unknownStyle)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["font_family": "Comic Sans"]])])), .unknownStyle)
        // Only a key that isn't a style is "unknown"; a style with a value it can't have is an invalid layout
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["font_weight": 450]])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["color": "red"]])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["font_size": 500]])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["align": "middle"]])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("i", "icon", ["name": "gift", "style": ["size": "huge"]])])), .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["padding": [1, 2, 3]])), .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["border": ["width": 2]])), .invalidLayout, "a border has a colour")
        XCTAssertEqual(reason(content([button], rootStyle: ["border": ["width": 2, "color": "#000000", "style": "dashed"]])), .unknownStyle)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["gradient": ["angle": 400, "stops": [["color": "#FF0000"], ["color": "#00FF00"]]]]])),
                       .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["gradient": ["stops": [["color": "#FF0000"]]]]])), .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["gradient": ["stops": [["color": "#FF0000"], ["color": "#00FF00", "to": 1]]]]])),
                       .unknownStyle)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["gradient": ["stops": [["color": "#FF0000"], ["color": "#00FF00"]]], "image": image]])),
                       .unknownStyle, "a fill is a gradient or an image")
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["image": "not-an-image-id"]])), .invalidLayout)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": ["pattern": "dots"]])), .unknownStyle)
        XCTAssertEqual(reason(content([button], rootStyle: ["background": [:] as [String: Any]])), .invalidLayout)
        XCTAssertEqual(reason(content([block("i", "icon", ["name": "skull"])])), .unknownIcon)
        XCTAssertEqual(reason(content([block("b", "button", ["text": "t_go", "action": ["type": "run_code"]])])), .unknownAction)
        XCTAssertEqual(reason(content([button], extra: ["carousel": [:]])), .unknownField)
        XCTAssertEqual(reason(content([button], extra: ["dismiss": ["shake": true]]), format: "dialog"), .unknownField)
    }

    func testAnActionCanOnlySitOnAButtonOrAWholeMessageTap() {
        // Hidden in another block, in a style, or on a format that has no whole-message tap
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "action": ["type": "web", "url": "https://x.example"]])])), .unknownField)
        XCTAssertEqual(reason(content([block("i", "image", ["asset_id": image, "alt": "t_alt", "tap_action": ["type": "close"]])])), .unknownField)
        XCTAssertEqual(reason(content([button], rootStyle: ["action": ["type": "close"]])), .unknownStyle)
        XCTAssertEqual(reason(content([button], extra: ["tap_action": ["type": "close"]]), format: "dialog"), .invalidLayout)
        XCTAssertEqual(reason(content([block("b", "button", ["text": "t_go"])])), .invalidLayout)
    }

    func testMatchMyAppOnlyTakesThemeStyles() {
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["font_size": 20]])], mode: "match_app")), .unknownStyle)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["color": "#FF0000"]])], mode: "match_app")), .invalidLayout,
                       "a colour there is one of the theme's")
        XCTAssertEqual(reason(content([button], mode: "match_app", rootStyle: ["background": ["gradient": ["stops": []]]])), .invalidLayout,
                       "gradients and image fills are for Custom design")
        XCTAssertEqual(reason(content([button], mode: "match_app", direction: "layered")), .invalidLayout)
        XCTAssertEqual(reason(content([button], mode: "match_app", extra: ["dark": ["mode": "custom"]])), .invalidLayout)
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([block("t", "text", ["text": "t_a", "style": ["color": "accent", "size": "large", "emphasis": "high"]])],
                                                           mode: "match_app", rootStyle: ["background": "surface", "corner": "pill"]), format: "inline_card"))
    }

    func testPositionsBelongToLayeredContainers() {
        let placed = block("t", "text", ["text": "t_a", "style": ["position": ["x": 10, "y": 10, "w": 100, "h": 20, "z": 2]]])
        XCTAssertEqual(reason(content([placed])), .invalidLayout)
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([placed], direction: "layered"), format: "dialog"))
        let outside = block("t", "text", ["text": "t_a", "style": ["position": ["x": 400]]])
        XCTAssertEqual(reason(content([outside], direction: "layered")), .invalidLayout)
        let between = block("t", "text", ["text": "t_a", "style": ["position": ["x": 10, "z": 2.5]]])
        XCTAssertEqual(reason(content([between], direction: "layered")), .invalidLayout, "layers are whole numbers")
        let extra = block("t", "text", ["text": "t_a", "style": ["position": ["x": 10, "rotate": 45]]])
        XCTAssertEqual(reason(content([extra], direction: "layered")), .unknownStyle)
    }

    func testImageBannersHoldTheImageAndButtonsOnly() {
        let picture = block("p", "image", ["asset_id": image, "alt": "t_alt"])
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([picture, button], mode: "image_banner"), format: "inline_card"))
        XCTAssertEqual(reason(content([picture, block("t", "text", ["text": "t_a"])], mode: "image_banner")), .invalidLayout)
        XCTAssertEqual(reason(content([button], mode: "image_banner")), .invalidLayout)
        XCTAssertEqual(reason(content([block("p", "image", ["asset_id": image])], mode: "image_banner")), .invalidLayout)   // no description
    }

    func testTheLimits() {
        let texts = (0..<30).map { block("t\($0)", "text", ["text": "t_a"]) }
        XCTAssertNoThrow(try MsgLayoutParser.parse(content(Array(texts.prefix(29))), format: "dialog"))   // 29 + the root = 30
        XCTAssertEqual(reason(content(texts)), .limitExceeded)
        let buttons = (0..<3).map { block("b\($0)", "button", ["text": "t_go", "action": ["type": "close"]]) }
        XCTAssertEqual(reason(content(buttons)), .limitExceeded)
        let images = (0..<4).map { block("i\($0)", "image", ["asset_id": image, "alt": "t_alt"]) }
        XCTAssertNoThrow(try MsgLayoutParser.parse(content(Array(images.prefix(3))), format: "dialog"))
        XCTAssertEqual(reason(content(images)), .limitExceeded)
        // Three levels of containers; a fourth is too deep
        func nest(_ depth: Int) -> [String: Any] {
            depth == 0 ? block("leaf", "text", ["text": "t_a"]) : block("c\(depth)", "container", ["children": [nest(depth - 1)]])
        }
        XCTAssertNoThrow(try MsgLayoutParser.parse(content([nest(2)]), format: "dialog"))
        XCTAssertEqual(reason(content([nest(3)])), .limitExceeded)
    }

    func testCarouselLimits() {
        func slide(_ id: String, images: Int = 0) -> [String: Any] {
            let pictures = (0..<images).map { block("p\(id)\($0)", "image", ["asset_id": image, "alt": "t_alt"]) }
            return ["id": id, "design_mode": "custom", "root": block("r\(id)", "container", ["children": pictures + [block("t\(id)", "text", ["text": "t_a"])]])]
        }
        func carousel(_ slides: [[String: Any]]) -> [String: Any] { ["schema_version": 1, "slides": slides] }
        XCTAssertEqual(reason(carousel([slide("a")]), format: "inline_carousel"), .limitExceeded)
        XCTAssertEqual(reason(carousel((0..<9).map { slide("s\($0)") }), format: "inline_carousel"), .limitExceeded)
        XCTAssertNoThrow(try MsgLayoutParser.parse(carousel((0..<8).map { slide("s\($0)", images: 1) }), format: "inline_carousel"))
        XCTAssertEqual(reason(carousel([slide("a", images: 2), slide("b")]), format: "inline_carousel"), .limitExceeded)
        XCTAssertEqual(reason(carousel([slide("a"), slide("a")]), format: "inline_carousel"), .invalidLayout)
        // Carousel settings never refuse a carousel: an interval it doesn't allow is the default, an unknown key is ignored
        XCTAssertEqual(try MsgLayoutParser.parse(["schema_version": 1, "slides": [slide("a"), slide("b")], "carousel": ["interval_seconds": 7]],
                                                 format: "inline_carousel").carousel?.intervalSeconds, 5)
        XCTAssertNotNil(try MsgLayoutParser.parse(["schema_version": 1, "slides": [slide("a"), slide("b")], "carousel": ["speed": "fast"]],
                                                  format: "inline_carousel").carousel)
        // Slides belong to carousels only
        XCTAssertEqual(reason(["schema_version": 1, "slides": [slide("a"), slide("b")]], format: "inline_card"), .unknownField)
    }

    func testCarouselSpacingSettingsAreReadAndNeverRefuseTheCarousel() throws {
        func settings(_ carousel: Any) throws -> MsgCarouselSettings {
            let slides: [[String: Any]] = ["a", "b"].map { id in
                ["id": id, "design_mode": "custom", "root": block("r\(id)", "container", ["children": [block("t\(id)", "text", ["text": "t_a"])]])]
            }
            return try XCTUnwrap(MsgLayoutParser.parse(["schema_version": 1, "slides": slides, "carousel": carousel], format: "inline_carousel").carousel)
        }
        // Set: each value as written
        let set = try settings(["slide_size": "centered_peek", "slide_gap": 16, "side_inset": 40, "slide_corner_radius": 12])
        XCTAssertEqual(set.slideSize, .centeredPeek)
        XCTAssertEqual([set.slideGap, set.sideInset, set.slideCornerRadius], [16, 40, 12])
        // The edges of each range, and a whole number written with a fraction
        let edges = try settings(["slide_size": "peek", "slide_gap": 32, "side_inset": 16.0, "slide_corner_radius": 24])
        XCTAssertEqual([edges.slideGap, edges.sideInset, edges.slideCornerRadius], [32, 16, 24])
        let low = try settings(["slide_size": "peek", "slide_gap": 0, "side_inset": 64, "slide_corner_radius": 0])
        XCTAssertEqual([low.slideGap, low.sideInset, low.slideCornerRadius], [0, 64, 0])
        // Not set: the defaults; the inset's follows the slide size
        let none = try settings([String: Any]())
        XCTAssertEqual(none.slideSize, .full)
        XCTAssertEqual([none.slideGap, none.sideInset, none.slideCornerRadius], [8, 32, 0])
        XCTAssertEqual(try settings(["slide_size": "centered_peek"]).sideInset, 24)
        XCTAssertEqual(try settings(["slide_size": "peek"]).sideInset, 32)
        // A slide size this phone doesn't know is "peek"; a key it doesn't know is ignored
        XCTAssertEqual(try settings(["slide_size": "stacked", "bounce": true]).slideSize, .peek)
        XCTAssertEqual(try settings(["slide_size": 3]).slideSize, .peek)
        // Out of range, not whole, not a number, a boolean, null: the default
        for bad: Any in [65, -1, 4.5, "8", true, NSNull(), [8]] {
            let read = try settings(["slide_size": "centered_peek", "slide_gap": bad, "side_inset": bad, "slide_corner_radius": bad])
            XCTAssertEqual([read.slideGap, read.sideInset, read.slideCornerRadius], [8, 24, 0], "\(bad)")
        }
        let wide = try settings(["slide_size": "peek", "side_inset": 65, "slide_corner_radius": 25])
        XCTAssertEqual([wide.sideInset, wide.slideCornerRadius], [32, 0])
        XCTAssertEqual(try settings(["slide_size": "peek", "side_inset": 15]).sideInset, 32)
        // Settings that aren't an object at all are the defaults
        XCTAssertEqual(try settings("peek").slideSize, .full)
    }

    func testIdsMustBeWellFormedAndUnique() {
        XCTAssertEqual(reason(content([block("same", "text", ["text": "t_a"]), block("same", "text", ["text": "t_a"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("has space", "text", ["text": "t_a"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "Not An Id"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", [:])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("i", "image", ["asset_id": "https://evil.example/x.png", "alt": "t_alt"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("c", "countdown", ["to": "tomorrow"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("p", "progress", ["goal_keys": []])])), .invalidLayout)
    }

    func testWrongTypesAreRefusedNotGuessed() {
        XCTAssertEqual(reason(content([block("t", "text", ["text": 5])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": "bold"])])), .invalidLayout)
        XCTAssertEqual(reason(content([block("t", "text", ["text": "t_a", "style": ["opacity": true]])])), .invalidLayout)
        XCTAssertEqual(reason(content([button], extra: ["dismiss": ["close_button": 1]]), format: "dialog"), .invalidLayout)
        XCTAssertEqual(reason(["schema_version": 1, "root": block("root", "container", ["children": "none"])]), .invalidLayout)
        XCTAssertEqual(reason(["schema_version": 1, "root": block("root", "container", ["children": [5]])]), .invalidLayout)
    }

    func testAFaultWhileParsingSkipsTheMessage() {
        MsgFault.arm(.parse, .error(nil), times: 1)
        defer { MsgFault.disarmAll() }
        XCTAssertEqual(reason(content([button])), .faultInjected)
    }

    func testEveryConformanceFixtureParses() throws {
        let cases = try XCTUnwrap((TestFiles.json("layout_conformance.json") as? [String: Any])?["cases"] as? [[String: Any]])
        for item in cases {
            let name = item["name"] as? String ?? ""
            if item["state"] != nil {
                // A Question or a Reveal: refused, first of all, unless its add-on draws it
                XCTAssertThrowsError(try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? ""), name) {
                    XCTAssertEqual($0 as? MsgSkipReason, .blockNotDrawn, name)
                }
                MsgBlockHost.installed = AddOn.shared
            }
            defer { MsgBlockHost.installed = nil }
            XCTAssertNoThrow(try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? ""), name)
        }
    }
}
