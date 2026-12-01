import Foundation
import os.log
@_spi(ClikgateEngage) import Clikgate

/// The in-app messages add-on (Clikgate Engage) and the Clikgate SDK versions it works with. It is installed apart
/// from the SDK, so an app could pair it with an SDK it wasn't made for: then it stays off for the launch (no
/// network call, nothing drawn) and says so in one line of the log. It never stops the app.
enum MsgAddOn {
    /// This add-on's version (`ClikgateEngage.podspec`).
    static let version = "1.0.0"
    /// The first Clikgate SDK version it works with, and the major version it no longer works with (the podspec's
    /// dependency says the same).
    static let firstSDK = "2.1.8"
    static let beforeMajor = 3
    /// The Clikgate SDK in the app.
    static let sdk = Clikgate.sdkVersion

    /// Whether it works with the Clikgate SDK in the app. Asked once; the line is logged then.
    static let works: Bool = {
        guard let line = refusal(sdk: Clikgate.sdkVersion) else { return true }
        os_log("%{public}@", log: OSLog(subsystem: "com.clikgate.messages", category: "in-app messages"), type: .error, line)
        return false
    }()

    /// Nil when the add-on works with Clikgate SDK `sdk`, else the line that says it doesn't.
    static func refusal(sdk: String) -> String? {
        let have = number(sdk)
        guard have < number(firstSDK) || have >= beforeMajor * 1_000_000 else { return nil }
        return "Clikgate Engage " + version + " needs Clikgate SDK " + firstSDK + " or later, before " + String(beforeMajor)
            + ".0 (this app has " + sdk.cut(20) + "): in-app messages are off."
    }

    /// A version's first three numbers as one ("2.1.8-beta.1": 2,001,008), or -1 when it doesn't start with three.
    private static func number(_ version: String) -> Int {
        var total = 0, part = 0, dots = 0, digits = 0
        for byte in version.utf8 {
            if byte >= 48, byte <= 57 {
                part = min(part * 10 + Int(byte - 48), 999)
                digits += 1
            } else if byte == 46, dots < 2, digits > 0 {
                total = total * 1_000 + part
                part = 0
                digits = 0
                dots += 1
            } else {
                break
            }
        }
        return dots == 2 && digits > 0 ? total * 1_000 + part : -1
    }
}
