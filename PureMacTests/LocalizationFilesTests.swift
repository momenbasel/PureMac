import XCTest

final class LocalizationFilesTests: XCTestCase {
    func testAddedLocalizationsExist() throws {
        let localizationFiles = try localizableStringsFiles()

        XCTAssertNotNil(localizationFiles["ko"])
        XCTAssertNotNil(localizationFiles["de"], "Expected de.lproj/Localizable.strings to exist")
        XCTAssertNotNil(localizationFiles["el"], "Expected el.lproj/Localizable.strings to exist")
        XCTAssertNotNil(localizationFiles["fa"], "Expected fa.lproj/Localizable.strings to exist")
        XCTAssertNotNil(localizationFiles["it"], "Expected it.lproj/Localizable.strings to exist")
        XCTAssertNotNil(localizationFiles["ru"], "Expected ru.lproj/Localizable.strings to exist")
        XCTAssertNotNil(localizationFiles["uk"], "Expected uk.lproj/Localizable.strings to exist")
    }

    func testBuiltAppBundleContainsAddedLocalizations() throws {
        for language in ["de", "el", "fa", "it", "ja", "ko", "ru", "uk", "zh-Hans", "zh-Hant"] {
            XCTAssertTrue(
                Bundle.main.localizations.contains(language),
                "Expected the built app bundle to register the \(language) localization"
            )
            for resource in ["Localizable", "InfoPlist", "ServicesMenu"] {
                XCTAssertNotNil(
                    Bundle.main.path(
                        forResource: resource,
                        ofType: "strings",
                        inDirectory: nil,
                        forLocalization: language
                    ),
                    "Expected the built app bundle to contain \(language).lproj/\(resource).strings"
                )
            }

            let localizablePath = try XCTUnwrap(
                Bundle.main.path(
                    forResource: "Localizable",
                    ofType: "strings",
                    inDirectory: nil,
                    forLocalization: language
                )
            )
            let localizationPath = URL(fileURLWithPath: localizablePath)
                .deletingLastPathComponent()
                .path
            let localizationBundle = try XCTUnwrap(Bundle(path: localizationPath))
            XCTAssertNotEqual(
                localizationBundle.localizedString(forKey: "Language", value: nil, table: nil),
                "Language",
                "Expected the \(language) localization bundle to resolve a translated sentinel value"
            )
        }
    }

    func testKoreanResourcesAndRemovalActionsResolveWithoutFallback() throws {
        let resources = try XCTUnwrap(Bundle.main.resourceURL)
        let english = resources.appendingPathComponent("en.lproj")
        let directory = resources.appendingPathComponent("ko.lproj")
        for table in ["InfoPlist.strings", "ServicesMenu.strings"] {
            let reference = try localizedStrings(in: english.appendingPathComponent(table))
            let translations = try localizedStrings(in: directory.appendingPathComponent(table))
            XCTAssertEqual(Set(translations.keys), Set(reference.keys), "ko: \(table)")
            for (key, value) in translations where key != "NSHumanReadableCopyright" {
                XCTAssertFalse(value.isEmpty, "ko: \(key)")
                XCTAssertNotEqual(value, reference[key], "ko: \(key)")
            }
        }

        let bundle = try XCTUnwrap(Bundle(url: directory))
        let actions = ["Move to Trash", "Delete Permanently", "Put Back"]
        let labels = actions.map { bundle.localizedString(forKey: $0, value: nil, table: nil) }
        XCTAssertEqual(Set(labels).count, actions.count, "ko: ambiguous removal or restore labels")
        for (key, label) in zip(actions, labels) {
            XCTAssertFalse(label.isEmpty)
            XCTAssertNotEqual(label, key, "ko: \(key)")
        }
    }

    func testKoreanStatusAndInterpolatedValues() throws {
        let files = try localizableStringsFiles()
        let url = try XCTUnwrap(files["ko"])
        let bundle = try XCTUnwrap(Bundle(url: url.deletingLastPathComponent()))
        XCTAssertEqual(String(localized: "On", bundle: bundle), "켬")
        XCTAssertEqual(String(localized: "Off", bundle: bundle), "끔")
        XCTAssertEqual(String(localized: "Clear", bundle: bundle), "선택 해제")
        XCTAssertNotEqual(String(localized: "Put Back", bundle: bundle), String(localized: "Put back", bundle: bundle))
        let available = "20 GB"
        let capacity = "100 GB"
        XCTAssertEqual(
            String(localized: "\(available) available of \(capacity)", bundle: bundle),
            "전체 100 GB 중 20 GB 사용 가능"
        )
    }

    func testKoreanAppleFeaturesAndBackupMessages() throws {
        let directory = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("ko.lproj")
        let table = try localizedStrings(in: directory.appendingPathComponent("AppleFeatures.strings"))
        XCTAssertFalse(table.isEmpty)
        for (key, value) in table {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertNotEqual(value, key)
            XCTAssertEqual(formatSignature(in: value), formatSignature(in: key), key)
            XCTAssertEqual(value.hasPrefix(" "), key.hasPrefix(" "), key)
        }
        let bundle = try XCTUnwrap(Bundle(url: directory))
        XCTAssertEqual(String(localized: "Features", table: "AppleFeatures", bundle: bundle), "기능")
        let path = "file:///example"
        let key = "Could not open %@. Open the app or guide manually."
        let expected = try XCTUnwrap(table[key])
        XCTAssertEqual(
            String(localized: "Could not open \(path). Open the app or guide manually.", table: "AppleFeatures", bundle: bundle),
            String(format: expected, path)
        )
    }

    func testAllLocalizableStringsFilesHaveEnglishKeyParity() throws {
        let localizationFiles = try localizableStringsFiles()
        let englishURL = try XCTUnwrap(
            localizationFiles["en"],
            "Expected en.lproj/Localizable.strings to exist"
        )
        let englishKeys = try localizedKeys(in: englishURL)

        for (language, fileURL) in localizationFiles where language != "en" {
            let languageKeys = try localizedKeys(in: fileURL)
            let missingKeys = englishKeys.subtracting(languageKeys).sorted()
            let extraKeys = languageKeys.subtracting(englishKeys).sorted()

            XCTAssertTrue(
                missingKeys.isEmpty,
                "\(language).lproj/Localizable.strings is missing keys:\n\(missingKeys.joined(separator: "\n"))"
            )
            XCTAssertTrue(
                extraKeys.isEmpty,
                "\(language).lproj/Localizable.strings has extra keys:\n\(extraKeys.joined(separator: "\n"))"
            )
        }
    }

    func testAllLocalizedValuesPreserveEnglishFormatSpecifiers() throws {
        let localizationFiles = try localizableStringsFiles()
        let englishURL = try XCTUnwrap(localizationFiles["en"])
        let englishStrings = try localizedStrings(in: englishURL)

        for (language, fileURL) in localizationFiles where language != "en" {
            let localizedStrings = try localizedStrings(in: fileURL)

            for (key, englishValue) in englishStrings {
                let localizedValue = try XCTUnwrap(localizedStrings[key])
                XCTAssertEqual(
                    formatSignature(in: localizedValue),
                    formatSignature(in: englishValue),
                    "\(language).lproj has incompatible format specifiers for key: \(key)"
                )
            }
        }
    }

    func testScanAndRemovalReviewAreTranslatedInEverySupportedLanguage() throws {
        let actionLabels = [
            "Scan this Mac",
            "Review cleanup",
            "Review removal",
            "Permanent · Delete files",
            "Move to Trash",
            "Review permanent deletion",
            "These items could not be moved to the Trash. Deleting them with administrator access cannot be undone."
        ]
        for (language, url) in try localizableStringsFiles() where language != "en" {
            let strings = try localizedStrings(in: url)
            for label in actionLabels {
                let translation = try XCTUnwrap(strings[label], "\(language): missing \(label)")
                XCTAssertFalse(translation.isEmpty, "\(language): empty translation for \(label)")
                XCTAssertNotEqual(translation, label, "\(language): English fallback for \(label)")
            }
        }
    }

    func testLocalizableStringsFilesDoNotContainDuplicateKeys() throws {
        for (language, fileURL) in try localizableStringsFiles() {
            let keys = try declaredKeys(in: fileURL)
            let duplicates = Dictionary(grouping: keys, by: { $0 })
                .filter { $0.value.count > 1 }
                .keys
                .sorted()

            XCTAssertTrue(
                duplicates.isEmpty,
                "\(language).lproj/Localizable.strings has duplicate keys:\n\(duplicates.joined(separator: "\n"))"
            )
        }
    }

    func testSimplifiedChineseRuntimeMessagesResolveInterpolatedKeys() throws {
        let localizationFiles = try localizableStringsFiles()
        let chineseURL = try XCTUnwrap(localizationFiles["zh-Hans"])
        let chineseStrings = try localizedStrings(in: chineseURL)
        let bundle = try XCTUnwrap(Bundle(path: chineseURL.deletingLastPathComponent().path))
        let path = "/tmp/PureMac Test/example.bin"
        let tool = "XcodeBuildMCP"
        let status: Int32 = 7
        let cases: [(key: String, value: String, arguments: [CVarArg])] = [
            (
                "Skipped symlink or unsafe path: %@",
                String(localized: "Skipped symlink or unsafe path: \(path)", bundle: bundle),
                [path]
            ),
            (
                "%@: Legacy DerivedData",
                String(localized: "\(tool): Legacy DerivedData", bundle: bundle),
                [tool]
            ),
            (
                "docker system prune failed (exit %d)",
                String(localized: "docker system prune failed (exit \(status))", bundle: bundle),
                [status]
            ),
            (
                "Homebrew exited with status %d.",
                String(localized: "Homebrew exited with status \(status).", bundle: bundle),
                [status]
            )
        ]

        for sample in cases {
            let format = try XCTUnwrap(chineseStrings[sample.key])
            XCTAssertNotEqual(format, sample.key)
            XCTAssertEqual(sample.value, String(format: format, arguments: sample.arguments))
        }
    }

    private func localizableStringsFiles() throws -> [String: URL] {
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let appSourceDirectory = sourceRoot.appendingPathComponent("PureMac")
        let contents = try FileManager.default.contentsOfDirectory(
            at: appSourceDirectory,
            includingPropertiesForKeys: [.isDirectoryKey]
        )

        return contents.reduce(into: [String: URL]()) { result, url in
            guard url.pathExtension == "lproj",
                  FileManager.default.fileExists(atPath: url.appendingPathComponent("Localizable.strings").path)
            else {
                return
            }

            result[url.deletingPathExtension().lastPathComponent] = url.appendingPathComponent("Localizable.strings")
        }
    }

    private func localizedKeys(in fileURL: URL) throws -> Set<String> {
        Set(try localizedStrings(in: fileURL).keys)
    }

    private func localizedStrings(in fileURL: URL) throws -> [String: String] {
        let data = try Data(contentsOf: fileURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)

        guard let strings = plist as? [String: String] else {
            XCTFail("\(fileURL.path) is not a valid Localizable.strings dictionary")
            return [:]
        }

        return strings
    }

    private func declaredKeys(in fileURL: URL) throws -> [String] {
        let contents = try String(contentsOf: fileURL, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"(?m)^"((?:\\.|[^"])*)"\s*="#)
        let range = NSRange(contents.startIndex..., in: contents)

        return regex.matches(in: contents, range: range).compactMap { match in
            Range(match.range(at: 1), in: contents).map { String(contents[$0]) }
        }
    }

    private func formatSignature(in value: String) -> [String] {
        let pattern = #"%(?:(\d+)\$)?(lld|llu|ld|lu|d|u|f|@|%)"#
        let regex = try! NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        var sequentialPosition = 1

        return regex.matches(in: value, range: range).compactMap { match in
            guard let typeRange = Range(match.range(at: 2), in: value) else { return nil }
            let type = String(value[typeRange])
            guard type != "%" else { return "literal-percent" }

            if let explicitRange = Range(match.range(at: 1), in: value),
               let position = Int(value[explicitRange]) {
                return "\(position):\(type)"
            }

            defer { sequentialPosition += 1 }
            return "\(sequentialPosition):\(type)"
        }
        .sorted()
    }
}
