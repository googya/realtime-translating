import Foundation
import Combine

/// User-tunable settings persisted in UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()

    private enum Key {
        static let sourceLanguage = "sourceLanguage"
        static let targetLanguage = "targetLanguage"
        static let pasteOnRelease = "pasteOnRelease"
        static let ollamaModel    = "ollamaModel"
        static let ollamaURL      = "ollamaURL"
        static let hotkey         = "hotkey"
    }

    @Published var sourceLanguage: Language {
        didSet { UserDefaults.standard.set(sourceLanguage.rawValue, forKey: Key.sourceLanguage) }
    }
    @Published var targetLanguage: Language {
        didSet { UserDefaults.standard.set(targetLanguage.rawValue, forKey: Key.targetLanguage) }
    }
    @Published var pasteOnRelease: Bool {
        didSet { UserDefaults.standard.set(pasteOnRelease, forKey: Key.pasteOnRelease) }
    }
    @Published var ollamaModel: String {
        didSet { UserDefaults.standard.set(ollamaModel, forKey: Key.ollamaModel) }
    }
    @Published var ollamaURL: String {
        didSet { UserDefaults.standard.set(ollamaURL, forKey: Key.ollamaURL) }
    }
    @Published var hotkey: HotkeyKind {
        didSet { UserDefaults.standard.set(hotkey.rawValue, forKey: Key.hotkey) }
    }

    private init() {
        let d = UserDefaults.standard
        self.sourceLanguage = Language(rawValue: d.string(forKey: Key.sourceLanguage) ?? "") ?? .auto
        self.targetLanguage = Language(rawValue: d.string(forKey: Key.targetLanguage) ?? "") ?? .auto
        self.pasteOnRelease = d.object(forKey: Key.pasteOnRelease) as? Bool ?? true
        self.ollamaModel    = d.string(forKey: Key.ollamaModel) ?? "qwen2.5:7b"
        self.ollamaURL      = d.string(forKey: Key.ollamaURL) ?? "http://localhost:11434"
        self.hotkey         = HotkeyKind(rawValue: d.string(forKey: Key.hotkey) ?? "") ?? .fn
    }

    /// Resolve the effective target language given the current source.
    func effectiveTarget(forDetected detected: Language) -> Language {
        if targetLanguage == .auto {
            return detected.defaultCounterpart
        }
        return targetLanguage
    }
}
