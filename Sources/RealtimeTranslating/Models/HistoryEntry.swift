import Foundation

struct HistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let timestamp: Date
    let sourceLanguage: Language
    let targetLanguage: Language
    let sourceText: String
    let translatedText: String

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        sourceLanguage: Language,
        targetLanguage: Language,
        sourceText: String,
        translatedText: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
    }
}
