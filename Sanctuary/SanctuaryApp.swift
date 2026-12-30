import BackgroundTasks
import SwiftUI

@main
struct SanctuaryApp: App {
    @State private var setup: AppSetup

    init() {
        let setup = AppSetup(configuration: .current)
        _setup = State(initialValue: setup)
        // Has to be said before the app has finished starting.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppSetup.processingTask, using: .main) { task in
            let work = Task { @MainActor in
                await setup.backUpWhileAway()
                task.setTaskCompleted(success: true)
            }
            // What is being sent carries on by itself, and the rest is picked up next time.
            task.expirationHandler = {
                work.cancel()
                task.setTaskCompleted(success: false)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(setup: setup)
        }
        .backgroundTask(.appRefresh(AppSetup.refreshTask)) {
            await setup.backUpWhileAway()
        }
        .backgroundTask(.urlSession(AppSetup.uploadSession)) {
            await setup.uploadsWokeTheApp()
        }
    }
}
