import Foundation
import Observation
import SanctuaryCore

/// The backup switch, its choices and where the run stands.
@MainActor
@Observable
public final class PhotoBackupModel {
    public enum State: Equatable {
        case off, running, upToDate, paused, waitingForWiFi
        /// Stopped by a problem that also affects the items still waiting.
        case stopped
    }

    public private(set) var state: State
    public private(set) var status = BackupStatus()
    /// Which part of the list is shown.
    public var category = BackupCategory.failed {
        didSet { refilter() }
    }
    /// The entries of the category being shown. Kept, so progress does not work through the whole list again.
    public private(set) var shown: [BackupEntry] = []
    /// When a run last ended with nothing left to send.
    public private(set) var lastBackup: Date?
    public private(set) var settings: BackupSettings
    /// Whether only the photos the user picked are backed up.
    public private(set) var isLimited = false
    public var message: String?

    private let backup: any PhotoBackupManager
    private let photos: any PhotoLibraryAccessor
    private let store: any BackupSettingsAccessor
    private let onSignInExpired: @MainActor () -> Void
    private let now: @Sendable () -> Date
    private var run: Task<Void, Never>?
    private var generation = 0
    private var pausedByUser = false

    public init(
        backup: any PhotoBackupManager, photos: any PhotoLibraryAccessor, settings: any BackupSettingsAccessor,
        now: @escaping @Sendable () -> Date = { Date() }, onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.backup = backup
        self.photos = photos
        self.store = settings
        self.onSignInExpired = onSignInExpired
        self.now = now
        let saved = settings.load()
        self.settings = saved
        state = saved.isOn ? .paused : .off
        lastBackup = saved.lastBackup
    }

    private func refilter() {
        shown = status.entries.filter { category.includes($0.state) }
    }

    /// True while the phone should stay awake.
    public var isRunning: Bool { state == .running }

    /// Starts a run if backup is on and the user has not paused it. Call when the app comes to the front.
    public func appeared() {
        if !pausedByUser {
            resume()
        }
    }

    /// Starts a run if backup is on.
    public func resume() {
        pausedByUser = false
        guard settings.isOn, run == nil else { return }
        start()
    }

    /// Sends everything that failed again, also what the server refused before.
    public func retryFailed() {
        guard settings.isOn else { return }
        start(retryRefused: true)
    }

    /// A run for when iOS wakes the app. One the user paused stays paused, and one that is going on is left to.
    public func runWhileAway() async {
        appeared()
        await finished()
    }

    public func turnOn() async {
        let access = await photos.requestAccess()
        guard access == .full || access == .limited else {
            message = errorText(for: SanctuaryError.photoAccessDenied)
            return
        }
        change { $0.isOn = true }
    }

    public func turnOff() {
        change { $0.isOn = false }
    }

    public func pause() {
        guard state == .running else { return }
        cancel()
        state = .paused
        pausedByUser = true
    }

    /// Saves a choice and starts over with it.
    public func change(_ work: (inout BackupSettings) -> Void) {
        work(&settings)
        store.save(settings)
        cancel()
        if settings.isOn {
            start()
        } else {
            state = .off
        }
    }

    /// Waits for the run in progress to end.
    public func finished() async {
        await run?.value
    }

    private func cancel() {
        run?.cancel()
        run = nil
        generation += 1
        status.stopped()
        refilter()
    }

    private func start(retryRefused: Bool = false) {
        cancel()
        state = .running
        pausedByUser = false
        isLimited = photos.access() == .limited
        let current = generation
        // One stream, so what the run says arrives in the order it was said.
        let (events, send) = AsyncStream.makeStream(of: BackupEvent.self)
        let working = Task { [settings, backup] in
            defer { send.finish() }
            return try await backup.run(settings, retryRefused: retryRefused) { send.yield($0) }
        }
        run = Task {
            await withTaskCancellationHandler {
                for await event in events {
                    show(event, of: current)
                }
                do {
                    let outcome = try await working.value
                    end(current, outcome == .finished ? .upToDate : .waitingForWiFi)
                } catch {
                    guard current == generation else { return }
                    end(current, .stopped)
                    if error as? SanctuaryError == .signInExpired {
                        onSignInExpired()
                    } else {
                        message = errorText(for: error)
                    }
                }
            } onCancel: {
                working.cancel()
            }
        }
    }

    private func end(_ finished: Int, _ result: State) {
        // A run that was replaced or paused has nothing more to say.
        guard finished == generation else { return }
        state = result
        status.stopped()
        refilter()
        run = nil
        if result == .upToDate && status.failed == 0 {
            lastBackup = now()
            settings.lastBackup = lastBackup
            store.save(settings)
        }
    }

    private func show(_ event: BackupEvent, of reporting: Int) {
        guard reporting == generation else { return }
        // Progress arrives far more often than a screen needs to be drawn again.
        if case .progress(let done) = event, done < 1, abs(done - status.fraction) < 0.01, status.retryingIn == nil {
            return
        }
        status.apply(event)
        switch event {
        case .planned, .changed: refilter()
        case .progress, .waiting: break
        }
    }
}
