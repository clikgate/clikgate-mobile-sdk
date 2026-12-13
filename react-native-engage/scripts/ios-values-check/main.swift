// Runs ios/ClikgateValuesRN.swift as it is, on the Mac: the way from the add-on's question for the app's values
// to JavaScript and back, with the add-on and JavaScript played by this file. See scripts/check_ios_values.sh.
import ClikgateMessages
import Foundation

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set(_ next: T) {
        lock.lock()
        value = next
        lock.unlock()
    }
    func change(_ how: (inout T) -> Void) {
        lock.lock()
        how(&value)
        lock.unlock()
    }
}

let checks = Box(0)
let failures = Box<[String]>([])

func check(_ ok: Bool, _ what: String, line: Int = #line) {
    checks.change { $0 += 1 }
    if !ok { failures.change { $0.append("line \(line): \(what)") } }
}

typealias Answer = [String: String?]

/// What JavaScript was sent: each question's number and names.
final class FakeJavaScript: @unchecked Sendable {
    let sent = Box<[(Int, [String])]>([])
    let takes = Box(true)
    var send: @Sendable (Int, [String]) -> Bool {
        { [self] number, needed in
            guard takes.get() else { return false }
            sent.change { $0.append((number, needed)) }
            return true
        }
    }
}

/// Asks as the add-on does and collects every reply to that question.
func ask(_ needed: [String]) -> Box<[Answer]> {
    let replies = Box<[Answer]>([])
    ClikgateMessages.source?(needed) { answer in replies.change { $0.append(answer) } }
    return replies
}

func same(_ answer: Answer?, _ expected: [String: String]) -> Bool {
    guard let answer = answer, answer.count == expected.count else { return false }
    for (name, value) in expected where answer[name] != .some(.some(value)) { return false }
    return true
}

let hub = ClikgateValuesRN.shared
let first = NSObject()
let second = NSObject()
let script = FakeJavaScript()

// 1. Before any JavaScript has a function, the add-on is given nothing
check(ClikgateMessages.given == 0, "nothing is given to the add-on at the start")
hub.listen(first, send: nil)
check(ClikgateMessages.given == 0, "a JavaScript without a function gives the add-on nothing")

// 2. The first JavaScript with a function: the add-on is given one function, once
hub.listen(first, send: script.send)
hub.listen(first, send: script.send)
check(ClikgateMessages.given == 1, "the add-on is given one function, once")

// 3. A question goes to JavaScript with a number and the names; the answer comes back by name, text only
var replies = ask(["first_name", "balance", "tier"])
check(script.sent.get().count == 1, "one question was sent")
var number = script.sent.get().last!.0
check(number >= 1 && script.sent.get().last!.1 == ["first_name", "balance", "tier"], "with its number and the names")
check(replies.get().isEmpty && hub.open == 1, "nothing is replied before JavaScript answers")
let given: NSDictionary = ["first_name": "Ada", "balance": NSNumber(value: 12400), "pin": "1234", "tier": NSNull()]
check(hub.answer(number, values: given), "the answer is taken")
check(replies.get().count == 1 && same(replies.get().first, ["first_name": "Ada"]),
      "only text, and only for the names asked, reaches the add-on")
check(hub.open == 0, "nothing stays open")

// 4. A second answer, a late one and one nobody asked for are dropped
check(!hub.answer(number, values: ["first_name": "Eve"]), "a second answer is dropped")
check(!hub.answer(9999, values: ["first_name": "Eve"]), "an answer to no question is dropped")
check(!hub.answer(0, values: ["first_name": "Eve"]), "nor to question 0")
check(replies.get().count == 1, "the add-on was replied to once")

// 5. JavaScript that can't be sent the question: replied with nothing at once
script.takes.set(false)
replies = ask(["first_name"])
check(replies.get().count == 1 && same(replies.get().first, [:]) && hub.open == 0, "an unsent question is answered with nothing at once")
script.takes.set(true)

// 6. The run of the JavaScript ends: open questions are answered with nothing, later answers dropped
let open1 = ask(["first_name"])
let open2 = ask(["balance"])
let numbers = script.sent.get().suffix(2).map { $0.0 }
check(hub.open == 2 && Set(numbers).count == 2, "two questions open, each with its own number")
hub.forget(second)
check(hub.open == 2 && open1.get().isEmpty, "a module that isn't the one listening changes nothing")
hub.forget(first)
check(open1.get().count == 1 && same(open1.get().first, [:]) && open2.get().count == 1 && same(open2.get().first, [:]),
      "the open questions are answered with nothing when the JavaScript goes")
check(hub.open == 0, "and none stays open")
check(!hub.answer(numbers[0], values: ["first_name": "Ada"]) && open1.get().count == 1, "an answer after that is dropped")

// 7. With no JavaScript: a question is answered with nothing at once, nothing is sent
let before = script.sent.get().count
replies = ask(["first_name"])
check(replies.get().count == 1 && same(replies.get().first, [:]) && script.sent.get().count == before, "no JavaScript: nothing at once")

// 8. The next run of the JavaScript: the same function of the add-on's asks it; the add-on is given nothing new
let next = FakeJavaScript()
hub.listen(second, send: next.send)
check(ClikgateMessages.given == 1, "the add-on keeps the one function across runs of the JavaScript")
replies = ask(["tier"])
number = next.sent.get().last!.0
check(next.sent.get().count == 1 && script.sent.get().count == before, "the new run is asked, not the old one")
hub.forget(first)
check(hub.open == 1, "the old run going changes nothing for the new one")
check(hub.answer(number, values: ["tier": "Gold"]) && same(replies.get().first, ["tier": "Gold"]), "and its answer arrives")

// 9. JavaScript says it has no function any more: open questions end, new ones aren't sent
let open3 = ask(["tier"])
hub.listen(second, send: nil)
check(open3.get().count == 1 && same(open3.get().first, [:]) && hub.open == 0, "no function any more: the open question ends with nothing")
let sentBefore = next.sent.get().count
replies = ask(["tier"])
check(replies.get().count == 1 && next.sent.get().count == sentBefore, "and the next isn't sent")
hub.listen(second, send: next.send)

// 10. A JavaScript that never answers: only so many stay open, the oldest is let go with nothing
var never: [Box<[Answer]>] = []
for _ in 0..<40 { never.append(ask(["first_name"])) }
check(hub.open == 16, "at most 16 questions stay open (\(hub.open))")
check(never.prefix(24).allSatisfy { $0.get().count == 1 && same($0.get().first, [:]) }, "the oldest were answered with nothing")
check(never.suffix(16).allSatisfy { $0.get().isEmpty }, "the newest still wait")
hub.listen(second, send: nil)
check(never.allSatisfy { $0.get().count == 1 } && hub.open == 0, "and all end, once each, when the function goes")
hub.listen(second, send: next.send)

// 11. An answer given from inside the send (JavaScript was faster than the call returned)
final class Fast: @unchecked Sendable {
    var send: @Sendable (Int, [String]) -> Bool {
        { number, needed in
            _ = ClikgateValuesRN.shared.answer(number, values: [needed[0]: "fast"] as NSDictionary)
            return true
        }
    }
}
hub.listen(second, send: Fast().send)
replies = ask(["first_name"])
check(replies.get().count == 1 && same(replies.get().first, ["first_name": "fast"]) && hub.open == 0, "an answer from inside the send is taken")

// 12. Many threads: the add-on asks from several, JavaScript answers from another; each question gets its own
// answer, exactly once
final class Echo: @unchecked Sendable {
    let queue = DispatchQueue(label: "javascript")
    var send: @Sendable (Int, [String]) -> Bool {
        { [queue] number, needed in
            queue.async {
                _ = ClikgateValuesRN.shared.answer(number, values: [needed[0]: "v-" + needed[0]] as NSDictionary)
                // And once more, late: dropped
                _ = ClikgateValuesRN.shared.answer(number, values: [needed[0]: "again"] as NSDictionary)
            }
            return true
        }
    }
}
let echo = Echo()
hub.listen(second, send: echo.send)
let total = 4000
let all = Box<[Int: [Answer]]>([:])
let done = DispatchGroup()
for _ in 0..<total { done.enter() }
DispatchQueue.concurrentPerform(iterations: total) { i in
    let name = "n\(i)"
    ClikgateMessages.source?([name]) { answer in
        all.change { $0[i, default: []].append(answer) }
        done.leave()
    }
}
check(done.wait(timeout: .now() + 30) == .success, "every question was answered")
echo.queue.sync {}
let got = all.get()
check(got.count == total, "each of \(total) questions has an answer (\(got.count))")
// A burst can pass 16 open questions; those let go got nothing, the others their own value, none another's
var own = 0, nothing = 0, wrong = 0
for (i, answers) in got {
    if answers.count != 1 { wrong += 1 } else if same(answers[0], ["n\(i)": "v-n\(i)"]) { own += 1 } else if same(answers[0], [:]) { nothing += 1 } else { wrong += 1 }
}
check(wrong == 0, "no question got two answers or another question's value (\(wrong))")
check(own > 0 && own + nothing == total, "own value \(own), nothing \(nothing)")
check(hub.open == 0, "nothing stays open after the burst (\(hub.open))")

// 13. A reload in the middle of a burst: nothing is left open, nothing is replied twice
let slow = FakeJavaScript()
hub.listen(second, send: slow.send)
let burst = Box<[Int: Int]>([:])
let third = NSObject()
DispatchQueue.concurrentPerform(iterations: 500) { i in
    if i == 250 {
        ClikgateValuesRN.shared.forget(second)
        ClikgateValuesRN.shared.listen(third, send: nil)
    }
    ClikgateMessages.source?(["n"]) { _ in burst.change { $0[i, default: 0] += 1 } }
}
hub.forget(third)
hub.listen(third, send: nil)
check(hub.open == 0, "nothing is open after the JavaScript went mid-burst (\(hub.open))")
check(burst.get().count == 500 && burst.get().values.allSatisfy { $0 == 1 }, "every question of the burst was answered exactly once")

let failed = failures.get()
if failed.isEmpty {
    print("check_ios_values: passed (\(checks.get()) checks)")
} else {
    print("check_ios_values: FAILED")
    for line in failed { print("  " + line) }
    exit(1)
}
