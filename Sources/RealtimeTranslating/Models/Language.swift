import Foundation

enum Language: String, CaseIterable, Codable {
    case auto
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja
    case ko

    var displayName: String {
        switch self {
        case .auto:   return "Auto (zh / en)"
        case .en:     return "English"
        case .zhHans: return "简体中文"
        case .zhHant: return "繁體中文"
        case .ja:     return "日本語"
        case .ko:     return "한국어"
        }
    }

    /// Locale identifier used for SFSpeechRecognizer / Ollama prompts.
    var localeIdentifier: String {
        switch self {
        case .auto:   return "auto"
        case .en:     return "en-US"
        case .zhHans: return "zh-CN"
        case .zhHant: return "zh-TW"
        case .ja:     return "ja-JP"
        case .ko:     return "ko-KR"
        }
    }

    /// Human-readable name used in the translation prompt.
    var promptName: String {
        switch self {
        case .auto:   return "the source language"
        case .en:     return "English"
        case .zhHans: return "Simplified Chinese"
        case .zhHant: return "Traditional Chinese"
        case .ja:     return "Japanese"
        case .ko:     return "Korean"
        }
    }

    /// Default counterpart when target == .auto.
    var defaultCounterpart: Language {
        switch self {
        case .zhHans, .zhHant, .ja, .ko: return .en
        case .en:                        return .zhHans
        case .auto:                      return .en
        }
    }
}
