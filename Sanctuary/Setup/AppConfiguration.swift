/// The choices that decide what the app is built from. `AppSetup` reads them once, at startup.
struct AppConfiguration: Sendable {
    /// Allows plain HTTP to addresses on the local network. iOS must allow it too, in Config/Debug-Info.plist.
    let allowsLocalHTTP: Bool

    static var current: AppConfiguration {
        #if DEBUG
        AppConfiguration(allowsLocalHTTP: true)
        #else
        AppConfiguration(allowsLocalHTTP: false)
        #endif
    }
}
