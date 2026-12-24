import SwiftUI

@main
struct SanctuaryApp: App {
    @State private var setup = AppSetup(configuration: .current)

    var body: some Scene {
        WindowGroup {
            RootView(setup: setup)
        }
    }
}
