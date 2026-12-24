import SanctuaryScreenModels
import SwiftUI

struct RootView: View {
    let setup: AppSetup

    var body: some View {
        if let server = setup.app.server {
            FilesView(server: server, app: setup.app, model: setup.makeFilesModel())
        } else {
            ConnectView(app: setup.app)
        }
    }
}
