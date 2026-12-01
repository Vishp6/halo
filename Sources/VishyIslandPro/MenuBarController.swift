import AppKit
import Combine

/// The menu bar icon: show/hide the island, quick timers, settings, quit.
@MainActor
final class MenuBarController: NSObject {
    private let model: IslandModel
    private let timer: TimerService
    private let settings: SettingsWindowController
    private let statusItem: NSStatusItem
    private let toggleItem: NSMenuItem
    private let pauseItem: NSMenuItem
    private let resetItem: NSMenuItem
    private let timerParent = NSMenuItem(title: "Start Timer", action: nil, keyEquivalent: "")
    private let expandItem = NSMenuItem(title: "Open Island", action: #selector(MenuBarController.openIsland), keyEquivalent: "")
    private let cleanItem = NSMenuItem(title: "Clean Keyboard (1 min)", action: #selector(MenuBarController.cleanKeyboard), keyEquivalent: "")
    private var cancellables = Set<AnyCancellable>()

    init(model: IslandModel, timer: TimerService, settings: SettingsWindowController) {
        self.model = model
        self.timer = timer
        self.settings = settings
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        toggleItem = NSMenuItem(title: "Hide Island", action: #selector(MenuBarController.toggleIsland), keyEquivalent: "")
        pauseItem = NSMenuItem(title: "Pause Timer", action: #selector(MenuBarController.toggleTimer), keyEquivalent: "")
        resetItem = NSMenuItem(title: "Reset Timer", action: #selector(MenuBarController.resetTimer), keyEquivalent: "")
        super.init()

        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "capsule.fill", accessibilityDescription: "Vishy Island Pro") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "Island"
            }
        }

        let menu = NSMenu()

        toggleItem.target = self
        menu.addItem(toggleItem)

        expandItem.target = self
        menu.addItem(expandItem)

        menu.addItem(NSMenuItem.separator())

        let timerMenu = NSMenu()
        timerMenu.autoenablesItems = false
        for minutes in TimerService.presets {
            let item = NSMenuItem(title: "\(minutes) min", action: #selector(MenuBarController.startPreset(_:)), keyEquivalent: "")
            item.tag = minutes
            item.target = self
            item.isEnabled = true
            timerMenu.addItem(item)
        }
        let focusItem = NSMenuItem(title: "Focus (25 min)", action: #selector(MenuBarController.startFocus), keyEquivalent: "")
        focusItem.target = self
        timerMenu.addItem(focusItem)
        timerMenu.addItem(NSMenuItem.separator())
        pauseItem.target = self
        resetItem.target = self
        timerMenu.addItem(pauseItem)
        timerMenu.addItem(resetItem)

        timerParent.submenu = timerMenu
        menu.addItem(timerParent)

        menu.addItem(NSMenuItem.separator())

        cleanItem.target = self
        menu.addItem(cleanItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(MenuBarController.openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(MenuBarController.checkUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let setupItem = NSMenuItem(title: "Permissions Setup…", action: #selector(MenuBarController.openSetup), keyEquivalent: "")
        setupItem.target = self
        menu.addItem(setupItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit Vishy Island Pro", action: #selector(MenuBarController.quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu

        model.$isVisible
            .sink { [weak self] visible in
                self?.toggleItem.title = visible ? "Hide Island" : "Show Island"
            }
            .store(in: &cancellables)

        timer.$state
            .sink { [weak self] state in
                self?.updateTimerItems(state)
            }
            .store(in: &cancellables)
    }

    private func updateTimerItems(_ state: TimerService.State) {
        switch state {
        case .idle:
            pauseItem.title = "Pause Timer"
            pauseItem.isEnabled = false
            resetItem.isEnabled = false
        case .running:
            pauseItem.title = "Pause Timer"
            pauseItem.isEnabled = true
            resetItem.isEnabled = true
        case .paused:
            pauseItem.title = "Resume Timer"
            pauseItem.isEnabled = true
            resetItem.isEnabled = true
        }
    }

    @objc private func toggleIsland() {
        model.isVisible.toggle()
    }

    @objc private func openIsland() {
        if !model.isVisible { model.isVisible = true }
        model.expand()
    }

    @objc private func startPreset(_ sender: NSMenuItem) {
        timer.start(minutes: sender.tag)
    }

    @objc private func startFocus() {
        timer.startFocus()
    }

    @objc private func toggleTimer() {
        timer.toggle()
    }

    @objc private func resetTimer() {
        timer.reset()
    }

    /// Hides menu items for features turned off in Settings.
    /// Settings… and Quit are never hidden, so Settings is always reachable.
    func setFeatures(timer timerOn: Bool, cleanKeyboard cleanOn: Bool, hidden: Set<String> = []) {
        timerParent.isHidden = !timerOn || hidden.contains("timer")
        cleanItem.isHidden = !cleanOn || hidden.contains("clean")
        toggleItem.isHidden = hidden.contains("toggle")
        expandItem.isHidden = hidden.contains("open")
    }

    @objc private func cleanKeyboard() {
        model.onCleanKeyboard?()
    }

    @objc private func checkUpdates() {
        Updater.shared.check(userInitiated: true)
    }

    @objc private func openSetup() {
        NotificationCenter.default.post(name: .showPermissionsSetup, object: nil)
    }

    @objc private func openSettings() {
        settings.show()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
