import XCTest
@testable import PureMac

final class AppLanguagePreferencesTests: XCTestCase {
    func testAddedLanguagesUseExpectedIdentifiers() {
        XCTAssertEqual(AppLanguage.korean.rawValue, "ko")
        XCTAssertEqual(AppLanguage.korean.displayName, "한국어")
        XCTAssertTrue(AppLanguage.allCases.contains(.korean))
        XCTAssertEqual(AppLanguage.german.rawValue, "de")
        XCTAssertEqual(AppLanguage.greek.rawValue, "el")
        XCTAssertEqual(AppLanguage.greek.displayName, "Greek")
        XCTAssertEqual(AppLanguage.italian.rawValue, "it")
        XCTAssertEqual(AppLanguage.italian.displayName, "Italian")
        XCTAssertEqual(AppLanguage.persian.rawValue, "fa")
        XCTAssertEqual(AppLanguage.persian.displayName, "Persian")
        XCTAssertEqual(AppLanguage.russian.rawValue, "ru")
        XCTAssertEqual(AppLanguage.ukrainian.rawValue, "uk")
        XCTAssertTrue(AppLanguage.allCases.contains(.german))
        XCTAssertTrue(AppLanguage.allCases.contains(.greek))
        XCTAssertTrue(AppLanguage.allCases.contains(.italian))
        XCTAssertTrue(AppLanguage.allCases.contains(.persian))
        XCTAssertTrue(AppLanguage.allCases.contains(.russian))
        XCTAssertTrue(AppLanguage.allCases.contains(.ukrainian))
    }

    func testApplyCustomLanguageSetsAppleLanguagesAndPreservesLocale() {
        let context = makeDefaults()
        let defaults = context.defaults
        defaults.set("pt_BR", forKey: "AppleLocale")

        AppLanguagePreferences.apply(.english, defaults: defaults)

        XCTAssertEqual(defaults.persistentDomain(forName: context.suiteName)?["AppleLanguages"] as? [String], ["en"])
        XCTAssertEqual(defaults.persistentDomain(forName: context.suiteName)?["AppleLocale"] as? String, "pt_BR")
    }

    func testApplyAddedLanguagesSetsAppleLanguages() {
        let context = makeDefaults()
        let defaults = context.defaults

        // A test language passed at launch overrides ordinary UserDefaults reads.
        // Check the value saved for the next launch in the isolated suite.
        for language in AppLanguage.allCases where language != .system {
            AppLanguagePreferences.apply(language, defaults: defaults)
            let saved = defaults.persistentDomain(forName: context.suiteName)
            XCTAssertEqual(saved?["AppleLanguages"] as? [String], [language.rawValue])
        }
    }

    func testApplySystemLanguageRemovesAppleLanguagesAndPreservesLocale() {
        let context = makeDefaults()
        let defaults = context.defaults
        defaults.set(["en"], forKey: "AppleLanguages")
        defaults.set("pt_BR", forKey: "AppleLocale")

        AppLanguagePreferences.apply(.system, defaults: defaults)

        XCTAssertNil(defaults.persistentDomain(forName: context.suiteName)?["AppleLanguages"])
        XCTAssertEqual(defaults.persistentDomain(forName: context.suiteName)?["AppleLocale"] as? String, "pt_BR")
    }

    private func makeDefaults() -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "PureMacTests.AppLanguagePreferences.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }
}
