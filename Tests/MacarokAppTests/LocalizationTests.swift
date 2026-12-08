import Foundation
import Testing
@testable import MacarokApp

@Suite("Localization (i18n)")
struct LocalizationTests {
    @Test func allSevenLanguagesHaveCompleteKeyParity() {
        let english = L10n.stringsTable(for: "en")
        #expect(english.count >= 200)

        for code in AppLanguage.supportedCodes {
            let table = L10n.stringsTable(for: code)
            #expect(table.count == english.count, "Locale \(code) has \(table.count) keys, expected \(english.count)")
            for key in english.keys {
                let value = table[key]
                #expect(value != nil && !value!.isEmpty, "Missing or empty key '\(key)' in locale \(code)")
            }
        }
    }

    @Test func naturalPlayerTerminologyAcrossAllLanguages() {
        #expect(L10n.tr("Visualizations", language: .english) == "Visualizations")
        #expect(L10n.tr("Visualizations", language: .french) == "Visualisations")
        #expect(L10n.tr("Visualizations", language: .german) == "Visualisierungen")
        #expect(L10n.tr("Visualizations", language: .italian) == "Visualizzazioni")
        #expect(L10n.tr("Visualizations", language: .spanish) == "Visualizaciones")
        #expect(L10n.tr("Visualizations", language: .chinese) == "可视化效果")
        #expect(L10n.tr("Visualizations", language: .japanese) == "ビジュアライザ")

        #expect(L10n.tr("Equalizer", language: .french) == "Égaliseur")
        #expect(L10n.tr("Equalizer", language: .german) == "Equalizer")
        #expect(L10n.tr("Equalizer", language: .italian) == "Equalizzatore")
        #expect(L10n.tr("Equalizer", language: .spanish) == "Ecualizador")
        #expect(L10n.tr("Equalizer", language: .chinese) == "均衡器")
        #expect(L10n.tr("Equalizer", language: .japanese) == "イコライザ")

        #expect(L10n.tr("Add After Current Track", language: .french) == "Lire ensuite")
        #expect(L10n.tr("Add After Current Track", language: .japanese) == "次に再生")
    }

    @Test func preferencesRoundTripsLanguageAndDefaultsLegacyJSONToSystem() throws {
        var prefs = AppPreferences()
        prefs.language = .japanese
        let encoded = try JSONEncoder().encode(prefs)
        let decoded = try JSONDecoder().decode(AppPreferences.self, from: encoded)
        #expect(decoded.language == .japanese)

        let legacyJSON = Data("{\"appearance\":\"dark\"}".utf8)
        let legacyDecoded = try JSONDecoder().decode(AppPreferences.self, from: legacyJSON)
        #expect(legacyDecoded.language == .system)
    }

    @MainActor
    @Test func enumTitlesRespondToActiveLanguageAndRestoreToEnglish() {
        let previous = L10n.activeLanguage
        defer { L10n.apply(previous, persistAppleLanguages: false) }

        L10n.apply(.french, persistAppleLanguages: false)
        #expect(CenterPage.visualizations.title == "Visualisations")
        #expect(ShortcutControlCategory.playback.title == "Lecture & Audio")

        L10n.apply(.german, persistAppleLanguages: false)
        #expect(CenterPage.playing.title == "Wiedergabe")
        #expect(LocalShortcutAction.commandPalette.title == "Befehlspalette")

        L10n.apply(.english, persistAppleLanguages: false)
        #expect(CenterPage.visualizations.title == "Visualizations")
    }
}
