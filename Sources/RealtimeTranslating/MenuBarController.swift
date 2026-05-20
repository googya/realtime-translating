import AppKit
import Combine

/// Owns the NSStatusItem and builds the menu lazily so it reflects current settings.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    /// Set by AppController; invoked when the user picks "Show History…".
    var onShowHistory: (() -> Void)?

    private let statusItem: NSStatusItem
    private let settings = Settings.shared
    private var cancellables: Set<AnyCancellable> = []

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "globe", accessibilityDescription: "Realtime Translating")
            button.image?.isTemplate = true
            button.toolTip = "Realtime Translating — hold the hotkey to translate"
        }
        rebuild()

        // Rebuild on settings changes so checkmarks track state.
        settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
    }

    func setStatus(_ text: String) {
        statusItem.button?.title = text.isEmpty ? "" : " \(text)"
    }

    // MARK: - NSMenuDelegate

    /// Refresh the Ollama model list right before the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        OllamaCatalog.shared.refresh(baseURL: settings.ollamaURL) { [weak self] in
            self?.rebuild()
        }
    }

    // MARK: - Build

    private func rebuild() {
        let menu = NSMenu()
        menu.delegate = self

        // Source language
        let srcItem = NSMenuItem(title: "Source language", action: nil, keyEquivalent: "")
        srcItem.submenu = buildLanguageSubmenu(includeAuto: true, current: settings.sourceLanguage) { [weak self] lang in
            self?.settings.sourceLanguage = lang
        }
        menu.addItem(srcItem)

        // Target language
        let dstItem = NSMenuItem(title: "Target language", action: nil, keyEquivalent: "")
        dstItem.submenu = buildLanguageSubmenu(includeAuto: true, current: settings.targetLanguage) { [weak self] lang in
            self?.settings.targetLanguage = lang
        }
        menu.addItem(dstItem)

        menu.addItem(.separator())

        // Hotkey
        let hotkeyItem = NSMenuItem(title: "Hotkey: \(settings.hotkey.displayName)", action: nil, keyEquivalent: "")
        hotkeyItem.submenu = buildHotkeySubmenu()
        menu.addItem(hotkeyItem)

        // Paste on release
        let pasteItem = NSMenuItem(
            title: "Paste on release",
            action: #selector(MenuActionTarget.togglePaste),
            keyEquivalent: ""
        )
        pasteItem.state = settings.pasteOnRelease ? .on : .off
        pasteItem.target = MenuActionTarget.shared
        menu.addItem(pasteItem)

        menu.addItem(.separator())

        // Ollama model picker
        let modelTitle = "Ollama model: \(settings.ollamaModel)"
        let modelItem = NSMenuItem(title: modelTitle, action: nil, keyEquivalent: "")
        modelItem.submenu = buildModelSubmenu()
        menu.addItem(modelItem)

        menu.addItem(.separator())

        // History
        let historyItem = NSMenuItem(
            title: "Show History…",
            action: #selector(MenuActionTarget.showHistory),
            keyEquivalent: "h"
        )
        historyItem.target = MenuActionTarget.shared
        menu.addItem(historyItem)
        MenuActionTarget.shared.onShowHistory = { [weak self] in self?.onShowHistory?() }

        menu.addItem(.separator())

        let aboutItem = NSMenuItem(
            title: "About Realtime Translating",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func buildLanguageSubmenu(
        includeAuto: Bool,
        current: Language,
        onSelect: @escaping (Language) -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        let langs: [Language] = (includeAuto ? [.auto] : []) + [.en, .zhHans, .zhHant, .ja, .ko]
        for lang in langs {
            let item = NSMenuItem(
                title: lang.displayName,
                action: #selector(MenuActionTarget.handleLanguagePick(_:)),
                keyEquivalent: ""
            )
            item.target = MenuActionTarget.shared
            item.state = (lang == current) ? .on : .off
            item.representedObject = LanguagePickContext(language: lang, callback: onSelect)
            menu.addItem(item)
        }
        return menu
    }

    private func buildHotkeySubmenu() -> NSMenu {
        let menu = NSMenu()
        for kind in HotkeyKind.allCases {
            let item = NSMenuItem(
                title: kind.displayName,
                action: #selector(MenuActionTarget.handleHotkeyPick(_:)),
                keyEquivalent: ""
            )
            item.target = MenuActionTarget.shared
            item.state = (kind == settings.hotkey) ? .on : .off
            item.representedObject = HotkeyPickContext(kind: kind)
            menu.addItem(item)
        }
        return menu
    }

    private func buildModelSubmenu() -> NSMenu {
        let menu = NSMenu()
        let models = OllamaCatalog.shared.models
        if models.isEmpty {
            let placeholder = NSMenuItem(title: "(no models found — run `ollama pull …`)", action: nil, keyEquivalent: "")
            placeholder.isEnabled = false
            menu.addItem(placeholder)
        } else {
            for name in models {
                let item = NSMenuItem(
                    title: name,
                    action: #selector(MenuActionTarget.handleModelPick(_:)),
                    keyEquivalent: ""
                )
                item.target = MenuActionTarget.shared
                item.state = (name == settings.ollamaModel) ? .on : .off
                item.representedObject = ModelPickContext(name: name)
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let refresh = NSMenuItem(title: "Refresh", action: #selector(MenuActionTarget.refreshModels), keyEquivalent: "r")
        refresh.target = MenuActionTarget.shared
        menu.addItem(refresh)
        return menu
    }
}

private final class LanguagePickContext {
    let language: Language
    let callback: (Language) -> Void
    init(language: Language, callback: @escaping (Language) -> Void) {
        self.language = language
        self.callback = callback
    }
}

private final class HotkeyPickContext {
    let kind: HotkeyKind
    init(kind: HotkeyKind) { self.kind = kind }
}

private final class ModelPickContext {
    let name: String
    init(name: String) { self.name = name }
}

/// Singleton @objc target so NSMenuItem actions land somewhere the menu can find.
@MainActor
private final class MenuActionTarget: NSObject {
    static let shared = MenuActionTarget()
    var onShowHistory: (() -> Void)?

    @objc func handleLanguagePick(_ sender: NSMenuItem) {
        guard let ctx = sender.representedObject as? LanguagePickContext else { return }
        ctx.callback(ctx.language)
    }

    @objc func handleHotkeyPick(_ sender: NSMenuItem) {
        guard let ctx = sender.representedObject as? HotkeyPickContext else { return }
        Settings.shared.hotkey = ctx.kind
    }

    @objc func handleModelPick(_ sender: NSMenuItem) {
        guard let ctx = sender.representedObject as? ModelPickContext else { return }
        Settings.shared.ollamaModel = ctx.name
    }

    @objc func refreshModels() {
        OllamaCatalog.shared.refresh(baseURL: Settings.shared.ollamaURL, maxAge: 0)
    }

    @objc func togglePaste() {
        Settings.shared.pasteOnRelease.toggle()
    }

    @objc func showHistory() {
        onShowHistory?()
    }
}
