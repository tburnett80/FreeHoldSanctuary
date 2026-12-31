import SanctuaryScreenModels
import SwiftUI

struct RootView: View {
    let setup: AppSetup

    var body: some View {
        if let server = setup.app.server {
            MainView(server: server, setup: setup)
        } else {
            ConnectView(app: setup.app)
                // Signing out can happen before there are tabs to clean up after.
                .onAppear { setup.forgetAccountModels() }
        }
    }
}
