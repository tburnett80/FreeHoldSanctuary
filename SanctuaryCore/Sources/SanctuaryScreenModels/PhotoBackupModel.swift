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
    /// Whether a run has counted the items since the app started. Until then the counts are the kept ones.
    public private(set) var isCounted = false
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
    /// The last run stopped because the server did not answer. It is tried again without being asked.
    public private(set) var isUnreachable = false
    /// What stopped the last run, when it is something that passes. It is tried again without being asked.
    public private(set) var passingProblem: String?
    /// What stopped the last run, when it stays until someone does something about it.
    public private(set) var problem: String?
    /// Nil until the device has said.
    public private(set) var connection: Connection?

    private let network: any NetworkAccessor
    /// Returns once it is known that sending is right.
    private let confirm: @MainActor () async throws -> Void
    private let retryAfter: Duration
    private var retrying: Task<Void, Never>?
    private let backup: any PhotoBackupManager
    private let photos: any PhotoLibraryAccessor
    private let store: any BackupSettingsAccessor
    private let onSignInExpired: @MainActor () -> Void
    private let onAccountChanged: @MainActor () -> Void
    private let now: @Sendable () -> Date
    private var run: Task<Void, Never>?
    private var generation = 0
    private var pausedByUser = false

    public init(
        backup: any PhotoBackupManager, photos: any PhotoLibraryAccessor, settings: any BackupSettingsAccessor,
        network: any NetworkAccessor, retryAfter: Duration = .seconds(60),
        now: @escaping @Sendable () -> Date = { Date() },
        confirm: @escaping @MainActor () async throws -> Void = {},
        onAccountChanged: @escaping @MainActor () -> Void = {},
        onSignInExpired: @escaping @MainActor () -> Void
    ) {
        self.confirm = confirm
        self.onAccountChanged = onAccountChanged
        self.network = network
        self.retryAfter = retryAfter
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
        shown = status.entries.filter { entry in
            category.includes(isDisconnected && entry.state == .uploading ? .waiting : entry.state)
        }
    }

    /// Whether nothing can be on its way just now.
    public var isDisconnected: Bool {
        isOffline || isHeldBack || isUnreachable || status.retryingIn != nil
    }

    /// What this run has counted, or what was last counted while none has. Nil when nothing ever was.
    public var totals: BackupTotals? {
        isCounted ? counted() : settings.lastTotals
    }

    private func counted() -> BackupTotals {
        BackupTotals(
            backedUp: status.backedUp, waiting: status.count(.waiting) + status.uploading, failed: status.failed,
            at: now())
    }

    /// The number to show for a category. Nil when it is not known.
    public func count(_ category: BackupCategory) -> Int? {
        guard let totals else { return nil }
        let sending = isDisconnected ? 0 : status.uploading
        return switch category {
        case .failed: totals.failed
        case .waiting: totals.waiting - sending
        case .uploading: sending
        case .backedUp: totals.backedUp
        }
    }

    /// True while the phone should stay awake.
    public var isRunning: Bool { state == .running }

    public var isOffline: Bool { connection == Connection.none }

    /// Whether "Wi-Fi only" is keeping files from being sent just now.
    public var isHeldBack: Bool { settings.wifiOnly && (connection == .metered || connection == Connection.none) }

    /// Follows the connection, and carries on when it can be used again. Returns when the screen that asked for it
    /// stops.
    public func watchConnection() async {
        for await now in network.updates() {
            connectionChanged(to: now)
        }
    }

    private func connectionChanged(to now: Connection) {
        let before = connection
        connection = now
        refilter()
        let usable = settings.wifiOnly ? now == .unmetered : now != .none
        guard usable, before != nil, before != now, !pausedByUser else { return }
        switch state {
        case .waitingForWiFi: resume()
        case .stopped where isUnreachable: resume()
        // Still waiting to reach the server, so there is nothing to lose by starting over now.
        case .running where status.retryingIn != nil && status.sending == nil: start()
        default: break
        }
    }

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

    /// Ends the run for good, before the account it is for goes away.
    public func stop() {
        cancel()
        pausedByUser = true
        state = settings.isOn ? .paused : .off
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
        retrying?.cancel()
        retrying = nil
        run?.cancel()
        run = nil
        generation += 1
        status.stopped()
        refilter()
    }

    private func start(retryRefused: Bool = false) {
        cancel()
        state = .running
        isUnreachable = false
        passingProblem = nil
        problem = nil
        // What the last run had to say is out of date.
        message = nil
        pausedByUser = false
        isLimited = photos.access() == .limited
        let current = generation
        // One stream, so what the run says arrives in the order it was said.
        let (events, send) = AsyncStream.makeStream(of: BackupEvent.self)
        let working = Task { [settings, backup, confirm] in
            defer { send.finish() }
            try await confirm()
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
                    // Not getting through without Wi-Fi is waiting for it, not a server that is down.
                    if error as? SanctuaryError == .unreachable, isHeldBack {
                        end(current, .waitingForWiFi)
                        return
                    }
                    end(current, .stopped)
                    if error as? SanctuaryError == .signInExpired {
                        onSignInExpired()
                    } else if error as? SanctuaryError == .unreachable {
                        // Said on the screen, not as an alert, as it mends itself.
                        isUnreachable = true
                        retryLater()
                    } else if isAboutTheAccount(error) {
                        onAccountChanged()
                    } else if isPassing(error) {
                        passingProblem = passingText(for: error)
                        retryLater()
                    } else {
                        // On the screen too: nobody asked for a run that starts by itself.
                        problem = errorText(for: error)
                    }
                }
            } onCancel: {
                working.cancel()
            }
        }
    }

    /// For a server that was off: the connection does not change when it comes back.
    private func retryLater() {
        retrying = Task { [weak self, retryAfter] in
            try? await Task.sleep(for: retryAfter)
            guard !Task.isCancelled, let self, state == .stopped, isUnreachable || passingProblem != nil else {
                return
            }
            resume()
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
            if isCounted, let lastBackup {
                settings.lastTotals?.at = lastBackup
            }
            store.save(settings)
        }
    }

    private func show(_ event: BackupEvent, of reporting: Int) {
        guard reporting == generation else { return }
        // Progress arrives far more often than a screen needs to be drawn again.
        if case .progress(let done) = event, done < 1, abs(done - status.fraction) < 0.01, status.retryingIn == nil {
            return
        }
        let wasDisconnected = isDisconnected
        status.apply(event)
        switch event {
        case .planned, .changed:
            isCounted = true
            settings.lastTotals = counted()
            store.save(settings)
            refilter()
        case .progress, .waiting:
            if wasDisconnected != isDisconnected {
                refilter()
            }
        }
    }
}
