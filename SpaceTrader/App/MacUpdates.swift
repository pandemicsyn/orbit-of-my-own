#if os(macOS)
import AppKit
import Observation
import Sparkle

/// Apple requires a numeric marketing version. The release tag distinguishes
/// consecutive betas of the same marketing version in Sparkle's dialogs.
private final class ReleaseDisplay: NSObject, SUVersionDisplay {
    let installed: String

    init(installed: String) { self.installed = installed }

    func formatUpdateVersion(fromUpdate update: SUAppcastItem,
                             andBundleDisplayVersion current: AutoreleasingUnsafeMutablePointer<NSString>,
                             withBundleVersion build: String) -> String {
        current.pointee = installed as NSString
        return update.displayVersionString
    }

    @objc(formatBundleDisplayVersion:withBundleVersion:matchingUpdate:)
    func formatBundleDisplayVersion(_ version: String, withBundleVersion build: String,
                                    matchingUpdate: SUAppcastItem?) -> String {
        installed
    }
}

/// One updater for the running app, shared by every window and career. Only
/// distribution builds set OrbitReleaseVersion. Dev tools and local builds
/// must never look for or install a public replacement.
@MainActor @Observable
final class MacUpdates: NSObject, SPUUpdaterDelegate, @preconcurrency SPUStandardUserDriverDelegate {
    enum Channel: String, CaseIterable {
        case stable = "Stable"
        case beta = "Beta"

        // Sparkle always includes untagged stable releases.
        var allowed: Set<String> { self == .beta ? ["beta"] : [] }
    }

    private static let preference = "OrbitUpdateChannel"
    private let defaults: UserDefaults
    private let currentStore: () -> GameStore
    let version: String?
    private(set) var channel: Channel
    private(set) var automaticallyChecks = false
    private(set) var canCheck = false
    private(set) var sessionActive = false
    private(set) var availableVersion: String? {
        didSet { onReminder?(availableVersion) }
    }
    @ObservationIgnored var onReminder: ((String?) -> Void)?
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    init(currentStore: @escaping () -> GameStore,
         version: String? = Bundle.main.object(forInfoDictionaryKey: "OrbitReleaseVersion") as? String,
         defaults: UserDefaults = .standard) {
        self.currentStore = currentStore
        self.defaults = defaults
        self.version = version.flatMap { $0.isEmpty ? nil : $0 }
        channel = defaults.string(forKey: Self.preference).flatMap(Channel.init(rawValue:))
            ?? (version?.contains("-") == true ? .beta : .stable)
        super.init()
    }

    func start() {
        guard version != nil, controller == nil else { return }
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        controller = driver
        let updater = driver.updater
        driver.startUpdater()
        automaticallyChecks = updater.automaticallyChecksForUpdates
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
            },
            updater.observe(\.sessionInProgress, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.sessionActive = updater.sessionInProgress }
            }
        ]
    }

    func setChannel(_ value: Channel) {
        guard version != nil, !sessionActive, channel != value else { return }
        channel = value
        defaults.set(value.rawValue, forKey: Self.preference)
        controller?.updater.resetUpdateCycle()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticallyChecks = updater.automaticallyChecksForUpdates
    }

    func check() {
        guard canCheck else { return }
        controller?.checkForUpdates(nil)
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> { channel.allowed }

    func standardUserDriverRequestsVersionDisplayer() -> (any SUVersionDisplay)? {
        version.map(ReleaseDisplay.init(installed:))
    }

    /// Ask the currently selected store at install time. A captain switch may
    /// have happened since the download began. A blank license has no save.
    func prepareForRelaunch() -> Bool {
        let store = currentStore()
        return store.needsLicense || store.saveNow()
    }

    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
        if prepareForRelaunch() { return true }
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "Orbit couldn’t save your captain"
            alert.informativeText = "The update stopped. Use Save Now in the game, then check for updates again."
            alert.runModal()
        }
        return false
    }

    // Let ordinary background checks put a reminder on the status item.
    // A click promotes the existing Sparkle session to a full release dialog.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                              andInImmediateFocus immediateFocus: Bool) -> Bool {
        update.isCriticalUpdate
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
                                                   state: SPUUserUpdateState) {
        if !handleShowingUpdate { availableVersion = update.displayVersionString }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        availableVersion = nil
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
#endif
