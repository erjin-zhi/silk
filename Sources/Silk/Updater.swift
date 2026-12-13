import AppKit
import Sparkle

@MainActor
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater(), didFinishCheck = Notification.Name("SilkUpdaterDidFinishCheck")
    private var updater: SPUUpdater?, userDriver: SPUStandardUserDriver?
    private(set) var unavailableReason: String?

    var isAvailable: Bool { updater != nil }
    var canCheckForUpdates: Bool { updater?.canCheckForUpdates ?? false }
    var lastCheckDate: Date? { updater?.lastUpdateCheckDate }
    var allowsAutomaticDownloads: Bool { updater?.allowsAutomaticUpdates ?? false }
    var automaticallyChecks: Bool { get { updater?.automaticallyChecksForUpdates ?? false } set { updater?.automaticallyChecksForUpdates = newValue } }
    var automaticallyDownloads: Bool { get { updater?.automaticallyDownloadsUpdates ?? false } set { updater?.automaticallyDownloadsUpdates = newValue } }

    func start(bundle: Bundle = .main) {
        guard updater == nil else { return }
        guard bundle.bundleURL.pathExtension == "app", bundle.bundleIdentifier != nil else { unavailableReason = "从 Silk.app 运行时才能检查更新"; return }
        guard bundle.object(forInfoDictionaryKey: "SUFeedURL") != nil, bundle.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { unavailableReason = "这个版本没有配置更新源"; return }
        let driver = SPUStandardUserDriver(hostBundle: bundle, delegate: nil)
        let u = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
        do { try u.start(); updater = u; userDriver = driver; unavailableReason = nil }
        catch { unavailableReason = "更新组件没能启动：\(error.localizedDescription)"; DebugHooks.log("Sparkle 启动失败：\(error)") }
    }

    func checkForUpdates() { updater?.checkForUpdates() }
    func checkInBackground() { updater?.checkForUpdatesInBackground() }
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        Task { @MainActor in NotificationCenter.default.post(name: Self.didFinishCheck, object: self) }
    }
}
