import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The app's own values in a message's words: asked for just before drawing, plain text only, never kept.
final class LocalValuesTests: XCTestCase {
    private let guardian = MsgGuard()
    private let names = MsgLocalNames(names: ["first_name", "balance"], fallbacks: ["first_name": "there"], limit: 60)

    /// A timer that never fires unless the test fires it.
    private final class Timer: @unchecked Sendable {
        let pending = Locked<[@Sendable () -> Void]>([])
        let asked = Locked<[Double]>([])
        func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) {
            asked.value.append(seconds)
            pending.value.append(work)
        }
        func fire() { pending.value.forEach { $0() } }
    }

    private func fill(_ locals: MsgLocalValues, _ texts: [String: String], _ local: MsgLocalNames? = nil) -> Locked<[([String: String], [String])]> {
        let answers = Locked<[([String: String], [String])]>([])
        locals.fill(texts, local ?? names, guardian: guardian, message: nil) { filled, fromApp in answers.value.append((filled, fromApp)) }
        return answers
    }

    func testTheAppIsAskedOnlyForNamesTheMessageUsesWasSignedWithAndTheAppDeclared() {
        let timer = Timer()
        let locals = MsgLocalValues(after: timer.after)
        let asked = Locked<[[String]]>([])
        locals.set(declared: ["first_name", "city"])
        locals.set(source: { names, answer in
            asked.value.append(names)
            answer(["first_name": "Ada", "balance": "9", "city": "Lagos"])
        })
        let answers = fill(locals, ["t": "Hi {{first_name}}, {{balance|some}} left in {{city}}"])
        XCTAssertEqual(asked.value, [["first_name"]], "balance isn't declared by the app, city isn't signed with the message")
        XCTAssertEqual(answers.value.count, 1)
        XCTAssertEqual(answers.value.first?.0["t"], "Hi \u{2068}Ada\u{2069}, some left in {{city}}")
        XCTAssertEqual(answers.value.first?.1, ["t"])
    }

    func testWordsWithoutANameAreHandedBackAtOnceAndNobodyIsAsked() {
        let timer = Timer()
        let locals = MsgLocalValues(after: timer.after)
        let asked = Locked(0)
        locals.set(declared: ["first_name"])
        locals.set(source: { _, answer in asked.value += 1; answer([:]) })
        let texts = ["a": "Plain words", "b": "A {brace} and {{another}} one"]
        let answers = fill(locals, texts)
        XCTAssertEqual(answers.value.first?.0, texts)
        XCTAssertEqual(answers.value.first?.1, [])
        XCTAssertEqual(asked.value, 0)
        XCTAssertEqual(timer.asked.value, [], "no wait either")
    }

    func testTheFallbackOrderIsTheUsesOwnThenTheMessagesThenNothing() {
        let locals = MsgLocalValues(after: Timer().after)
        let answers = fill(locals, ["a": "Hi {{first_name|friend}}!", "b": "Hi {{ first_name }}!", "c": "You have {{balance}}.", "d": "Hi {first_name}, {balance|0} left"])
        let filled = answers.value.first?.0
        XCTAssertEqual(filled?["a"], "Hi friend!")
        XCTAssertEqual(filled?["b"], "Hi there!")
        XCTAssertEqual(filled?["c"], "You have .")
        XCTAssertEqual(filled?["d"], "Hi there, 0 left")
        XCTAssertEqual(answers.value.first?.1, [], "no text holds a value of the app's")
    }

    func testAnAppThatTakesLongerThan300MillisecondsGetsTheFallbackAndItsLateAnswerIsDropped() {
        let timer = Timer()
        let locals = MsgLocalValues(after: timer.after)
        let late = Locked<(@Sendable ([String: Any]?) -> Void)?>(nil)
        locals.set(declared: ["first_name"])
        locals.set(source: { _, answer in late.value = answer })
        let answers = fill(locals, ["t": "Hi {{first_name}}"])
        XCTAssertEqual(answers.value.count, 0, "waiting for the app")
        XCTAssertEqual(timer.asked.value, [0.3])
        timer.fire()
        XCTAssertEqual(answers.value.first?.0["t"], "Hi there")
        late.value?(["first_name": "Ada"])
        XCTAssertEqual(answers.value.count, 1, "answered once")
        XCTAssertEqual(answers.value.first?.1, [])
    }

    func testTheRealTimerIs300Milliseconds() {
        let locals = MsgLocalValues()
        locals.set(declared: ["first_name"])
        locals.set(source: { _, _ in })
        let done = expectation(description: "fallback")
        let began = Date()
        locals.fill(["t": "Hi {{first_name}}"], names, guardian: guardian, message: nil) { filled, _ in
            XCTAssertEqual(filled["t"], "Hi there")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        let took = Date().timeIntervalSince(began)
        XCTAssertGreaterThanOrEqual(took, 0.29)
        XCTAssertLessThan(took, 2)
    }

    func testAValueIsPlainTextWithoutControlOrDirectionCharactersCutToTheLimit() {
        XCTAssertEqual(MsgLocalValues.clean("  Ada  ", limit: 60), "Ada")
        XCTAssertNil(MsgLocalValues.clean(12, limit: 60), "not text")
        XCTAssertNil(MsgLocalValues.clean(["a"], limit: 60))
        XCTAssertNil(MsgLocalValues.clean(nil, limit: 60))
        XCTAssertNil(MsgLocalValues.clean("   ", limit: 60))
        XCTAssertNil(MsgLocalValues.clean("\u{202E}\u{2066}\u{0007}", limit: 60))
        XCTAssertEqual(MsgLocalValues.clean("A\u{0000}d\na\u{007F}\u{0085}", limit: 60), "Ada")
        XCTAssertEqual(MsgLocalValues.clean("\u{202E}evil\u{202C} \u{2066}x\u{2069}\u{200F}\u{200E}\u{061C}\u{FEFF}\u{2028}\u{2029}", limit: 60), "evil x")
        XCTAssertEqual(MsgLocalValues.clean(String(repeating: "x", count: 200), limit: 60)?.count, 60)
        XCTAssertEqual(MsgLocalValues.clean("abcdefgh", limit: 3), "abc")
        XCTAssertEqual(MsgLocalValues.clean("Zoë 👋🏽 ₦5,000", limit: 60), "Zoë 👋🏽 ₦5,000")
        // The organisation's limit is held to 1 to 60
        let timer = Timer()
        let locals = MsgLocalValues(after: timer.after)
        locals.set(declared: ["first_name"])
        locals.set(source: { _, answer in answer(["first_name": String(repeating: "y", count: 100)]) })
        var wide = names
        wide.limit = 500
        XCTAssertEqual(fill(locals, ["t": "{{first_name}}"], wide).value.first?.0["t"], "\u{2068}" + String(repeating: "y", count: 60) + "\u{2069}")
        wide.limit = 0
        XCTAssertEqual(fill(locals, ["t": "{{first_name}}"], wide).value.first?.0["t"], "\u{2068}y\u{2069}")
    }

    func testAValueThatLooksLikeANameOrMarkupStaysTextAndIsNeverFilledAgain() {
        let locals = MsgLocalValues(after: Timer().after)
        locals.set(declared: ["first_name", "balance"])
        locals.set(source: { _, answer in answer(["first_name": "{{balance}}", "balance": "<b>{first_name}</b>"]) })
        let filled = fill(locals, ["t": "{{first_name}} / {{balance}}"]).value.first?.0
        XCTAssertEqual(filled?["t"], "\u{2068}{{balance}}\u{2069} / \u{2068}<b>{first_name}</b>\u{2069}")
    }

    func testNothingIsKeptAfterTheCallAndTheAppIsAskedAgainEveryTime() {
        let locals = MsgLocalValues(after: Timer().after)
        let asked = Locked(0)
        locals.set(declared: ["first_name"])
        locals.set(source: { _, answer in
            asked.value += 1
            answer(["first_name": asked.value == 1 ? "Ada" : nil as Any? as Any])
        })
        XCTAssertEqual(fill(locals, ["t": "Hi {{first_name}}"]).value.first?.0["t"], "Hi \u{2068}Ada\u{2069}")
        XCTAssertEqual(fill(locals, ["t": "Hi {{first_name}}"]).value.first?.0["t"], "Hi there", "the first answer was not kept")
        XCTAssertEqual(asked.value, 2)
        // No stored field of the filler can hold a value: it has the names, the way to ask, and nothing else
        let fields = Mirror(reflecting: locals).children.compactMap { $0.label }
        XCTAssertEqual(Set(fields), ["lock", "declared", "source", "asking", "after"])
    }

    func testAFaultWhileAskingShowsTheFallbacks() {
        defer { MsgFault.disarmAll() }
        let locals = MsgLocalValues(after: Timer().after)
        locals.set(declared: ["first_name"])
        locals.set(source: { _, answer in answer(["first_name": "Ada"]) })
        MsgFault.arm(.localValues, .error(nil))
        XCTAssertEqual(fill(locals, ["t": "Hi {{first_name}}"]).value.first?.0["t"], "Hi there")
        MsgFault.disarmAll()
        XCTAssertEqual(fill(locals, ["t": "Hi {{first_name}}"]).value.first?.0["t"], "Hi \u{2068}Ada\u{2069}", "and it is asked again afterwards")
    }

    func testNames() {
        for name in ["a", "first_name", "A1", "x_9", String(repeating: "a", count: 40)] { XCTAssertTrue(MsgLocalValues.isName(name), name) }
        for name in ["", "1a", "_a", "a-b", "a b", "é", String(repeating: "a", count: 41)] { XCTAssertFalse(MsgLocalValues.isName(name), name) }
    }
}
