import Foundation

/// The code that pairs a phone with the dashboard ("Preview on my phone", "Show now").
///
/// The dashboard's QR code holds `clikgate-pair:<code>`; the same code can be typed in. A test build pairs, and so
/// does the store's app. The SDK never asks for the camera: the app's own scanner, a link the phone opens, or a
/// text field hands the text to the pairing call. A code works once, for ten minutes, and whoever made it
/// confirms the phone in the dashboard before anything is sent to it.
///
/// With the code go the phone's model and a preview ID the phone makes for this pairing.
enum MsgPairCode {
    static let prefix = "clikgate-pair:"

    /// The pairing code in `text`: either the bare code or the QR code's `clikgate-pair:<code>`. Nil unless it
    /// is 6 to 12 letters and digits.
    static func parse(_ text: String) -> String? {
        var code = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if code.lowercased().hasPrefix(prefix) { code = String(code.dropFirst(prefix.count)) }
        code = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let bytes = Array(code.utf8)
        guard (6...12).contains(bytes.count), bytes.allSatisfy(MsgPattern.isAlphanumeric) else { return nil }
        return code
    }

    /// A new preview ID, which a phone makes itself each time it is paired: `pvw_` and 160 bits from the system's
    /// secure random source, as 32 letters and digits. A preview of a draft is signed for one phone's preview ID
    /// and only that phone shows it. Clikgate learns the ID and never chooses it, so nobody can have one signed
    /// preview meant for two phones.
    static func newPreviewId() -> String {
        var random = SystemRandomNumberGenerator()
        var bits = (random.next(), random.next(), random.next())
        let bytes = Data(bytes: &bits, count: 20)
        // (Sixteen characters for each ten bytes)
        return "pvw_" + MsgSigning.base32(bytes) + MsgSigning.base32(bytes.subdata(in: 10..<20))
    }

    /// The phone's model as the system names it ("iPhone15,2"): the dashboard shows it to whoever confirms the
    /// phone, and with a preview's picture. "iPhone" when the system's name isn't letters, digits, `,` and `_`.
    static func model() -> String {
        var model = [CChar](repeating: 0, count: 64), length = 64
        #if targetEnvironment(simulator)
        let machine = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        #else
        let machine = sysctlbyname("hw.machine", &model, &length, nil, 0) == 0 ? String(cString: model) : ""
        #endif
        return MsgPattern.matches(machine, 1, 80, upper: true, extra: ",_") ? machine : "iPhone"
    }
}
