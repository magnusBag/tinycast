import AppKit

/// The palette's window onto one T3 Code thread: opening it, and every action the chat offers.
@MainActor
final class T3ChatCoordinator {
    let chat: T3ChatManager
    let settings: T3ChatSettings
    private let appIndex: AppIndex
    private let palette: PaletteState
    private let paletteCoordinator: PaletteCoordinator
    private let settingsCoordinator: SettingsCoordinator
    private let showMessage: (String, DialogTone) -> Void
    private var wakeObserver: NotificationToken?

    init(
        chat: T3ChatManager, settings: T3ChatSettings, appIndex: AppIndex, palette: PaletteState,
        paletteCoordinator: PaletteCoordinator, settingsCoordinator: SettingsCoordinator,
        showMessage: @escaping (String, DialogTone) -> Void
    ) {
        self.chat = chat
        self.settings = settings
        self.appIndex = appIndex
        self.palette = palette
        self.paletteCoordinator = paletteCoordinator
        self.settingsCoordinator = settingsCoordinator
        self.showMessage = showMessage
    }

    func applySettings() {
        let isEnabled = settings.isEnabled
        appIndex.setCommandsVisible([.t3Chat], isEnabled)
        chat.use(isEnabled ? settings.connection?.target : nil)
        if isEnabled {
            reconnectOnWake()
        } else {
            wakeObserver = nil
            if palette.mode == .t3Chat { palette.prepare(mode: .launcher) }
        }
    }

    /// A connection made before sleep looks alive long after it is dead.
    private func reconnectOnWake() {
        guard wakeObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.chat.reconnect(evenIfLive: true) }
        }
        wakeObserver = NotificationToken(token, center: center)
    }

    func toggle() {
        guard settings.isEnabled else { return }
        guard !paletteCoordinator.isShowing(.t3Chat) else { return paletteCoordinator.hidePalette() }
        chat.reconnect()
        paletteCoordinator.showPalette(mode: .t3Chat)
    }

    func screen(vm: PaletteState) -> T3ChatScreen {
        T3ChatScreen(
            vm: vm, chat: chat, title: title,
            effects: .init(
                stopRun: stopRun, copyLastReply: copyLastReply, showSettings: showSettings))
    }

    private var title: String {
        let live = chat.thread.title
        return live.isEmpty ? settings.connection?.threadTitle ?? CommandID.t3Chat.name : live
    }

    private func stopRun() {
        Task {
            guard await !chat.stopRun() else { return }
            showMessage(String(localized: "T3 Code didn’t stop the agent."), .danger)
        }
    }

    private func copyLastReply() {
        guard let lastReply = chat.lastReply else { return }
        Paster.copyPlainText(lastReply)
    }

    private func showSettings() {
        if paletteCoordinator.isVisible { paletteCoordinator.hidePalette(restoreFocus: false) }
        settingsCoordinator.showSettings(tab: .t3Code)
    }
}
