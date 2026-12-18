import Foundation
@_spi(ClikgateEngage) import ClikgateReactNative

/// The in-app messages add-on (Clikgate Engage) and the Clikgate SDK versions it works with. The package managers
/// hold an app to them: CocoaPods by the podspec's range, Swift Package Manager because the add-on and the SDK come
/// from the same package version. The add-on doesn't check again at start. The dashboard learns all three from the
/// setup report and the manifest call.
enum MsgAddOn {
    /// This add-on's version (`ClikgateEngage.podspec`).
    static let version = "1.0.0"
    /// The first Clikgate SDK version it works with (the podspec's range starts there and ends before 3.0).
    static let firstSDK = "2.1.8"
    /// The Clikgate SDK in the app.
    static let sdk = Clikgate.sdkVersion
    /// The package that wraps the add-on, when one does (React Native, Flutter): its name as the Clikgate SDK's
    /// own wrapper is called with its version after a `/`, the oldest version of the framework's Clikgate SDK
    /// package it works with, and what a phone preview says drew the message. Empty in a native app.
    static let wrapper = MsgSharedList()
}
