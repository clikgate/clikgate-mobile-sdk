import Foundation

/// The code that pairs a test phone with the dashboard ("Preview on my phone", "Show now").
///
/// The dashboard's QR code holds `clikgate-pair:<code>`; the same code can be typed in. Pairing is for apps built
/// with a test key only (the server refuses live keys), and the SDK never asks for the camera: the app's own
/// scanner, a link the phone opens, or a text field hands the text to the pairing call.
///
/// **Extension point.** The test tools send the code this returns to the pairing endpoint.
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
}
