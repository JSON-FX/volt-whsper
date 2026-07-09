import XCTest
@testable import VoltWhispr

final class VocabularyTests: XCTestCase {
    func testParsesNewlinesAndCommasTrimsAndDedupes() {
        let raw = "FI, NO,UK\nDE\n  CA  \n\nhub and spoke\nfi"
        XCTAssertEqual(
            Vocabulary.terms(from: raw),
            ["FI", "NO", "UK", "DE", "CA", "hub and spoke"]  // "fi" dropped as dup of "FI"
        )
    }

    func testEmptyStringYieldsNoTerms() {
        XCTAssertEqual(Vocabulary.terms(from: "   \n , \n"), [])
    }

    func testAppSettingsPersistsRawAndDerivesTerms() {
        let d = UserDefaults(suiteName: "vocab.\(UUID().uuidString)")!
        let s = AppSettings(defaults: d)
        s.customVocabularyRaw = "SSH\ndownstream registration"
        XCTAssertEqual(AppSettings(defaults: d).customVocabularyRaw, "SSH\ndownstream registration")
        XCTAssertEqual(s.vocabularyTerms, ["SSH", "downstream registration"])
    }

    func testHandlesWindowsAndClassicMacLineEndings() {
        XCTAssertEqual(Vocabulary.terms(from: "FI\r\nNO\rUK"), ["FI", "NO", "UK"])
    }
}
