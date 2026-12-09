import Foundation
import Network

/// Whether this Mac can reach the internet (tests fake it).
protocol NetworkPathSource: AnyObject {
    /// Starts watching: `update` runs on the main thread with the current state, then each change.
    func start(_ update: @escaping (_ online: Bool) -> Void)
}

/// NWPathMonitor: offline only when it says `.unsatisfied` (airplane mode, no Wi-Fi or cable).
final class SystemNetworkPath: NetworkPathSource {
    private let monitor = NWPathMonitor()

    func start(_ update: @escaping (Bool) -> Void) {
        monitor.pathUpdateHandler = { path in
            let online = path.status != .unsatisfied
            DispatchQueue.main.async { update(online) }
        }
        monitor.start(queue: DispatchQueue(label: "DictationApp.network-path"))
    }
}

/// Always the same answer: tests, and `AppServices` made without a real one.
final class FixedNetworkPath: NetworkPathSource {
    private let online: Bool
    init(online: Bool = true) { self.online = online }
    func start(_ update: @escaping (Bool) -> Void) { update(online) }
}

/// Tells `AppSettings` whether the internet is there, so a mode that needs it (Online, Max Speed, a
/// custom setup with a cloud model) falls back to Offline while it isn't (`effectiveSetup`), and
/// back again when it returns. The stored choice is never changed.
final class NetworkWatch {
    private let settings: AppSettings
    private let source: NetworkPathSource
    private let log: CloudLog
    /// The internet came or went (after `settings.networkAvailable` changed).
    var onChange: () -> Void = {}

    init(settings: AppSettings, source: NetworkPathSource, log: CloudLog = .speech) {
        self.settings = settings
        self.source = source
        self.log = log
    }

    /// Seconds offline before it counts: switching Wi-Fi networks or waking from sleep drops the path
    /// for a moment, and each drop would otherwise load Offline's 2.6 GB model and drop it again.
    var offlineAfter: TimeInterval = 4
    private var goingOffline: DispatchWorkItem?

    func start() {
        source.start { [weak self] online in
            guard let self else { return }
            self.goingOffline?.cancel()
            self.goingOffline = nil
            if online { return self.apply(true) }
            guard self.settings.networkAvailable else { return }
            let work = DispatchWorkItem { [weak self] in self?.apply(false) }
            self.goingOffline = work
            DispatchQueue.main.asyncAfter(deadline: .now() + self.offlineAfter, execute: work)
        }
    }

    private func apply(_ online: Bool) {
        guard online != settings.networkAvailable else { return }
        settings.networkAvailable = online
        let setup = settings.setup
        if setup.needsNetwork {
            log.notice(online ? "network: back; dictations use \(setup.title) again"
                              : "network: none; \(setup.title) dictations use \(DictationSetup.onDevice.title) until it's back")
        }
        onChange()
    }
}

/// Keeps in memory the on-device speech models the mode in use needs, and only those: the effective
/// setup's model (`AppSettings.localModel`) and, in Auto route, Qwen too (`routeModel`). Online needs
/// none, so switching to it frees them all; falling back to Offline without internet gets its model
/// ready (if it's downloaded) so the first offline dictation isn't a cold load. Call `update()`
/// after any settings change, when the internet comes or goes, and when a dictation is done:
/// mid-dictation it waits (that dictation keeps the models it started with).
@MainActor
final class LocalModelKeeper {
    private let settings: AppSettings
    private let isBusy: () -> Bool
    private var kept: [String]

    init(settings: AppSettings, isBusy: @escaping () -> Bool = { false }) {
        self.settings = settings
        self.isBusy = isBusy
        kept = Self.wanted(settings)
    }

    /// The repos the effective setup uses.
    static func wanted(_ settings: AppSettings) -> [String] {
        guard let id = settings.effectiveSetup.localModelID else { return [] }
        return [settings.localModel(id).repo] + (settings.routeModel(id).map { [$0.repo] } ?? [])
    }

    func update() {
        let wanted = Self.wanted(settings)
        guard wanted != kept, !isBusy() else { return }
        let old = kept
        kept = wanted
        for repo in old where !wanted.contains(repo) { settings.localModelNamed(repo).unload() }
        for repo in wanted {
            let model = settings.localModelNamed(repo)
            // Without internet only one already downloaded can be got ready.
            if settings.networkAvailable || model.isDownloaded { model.prepare() }
        }
    }
}
