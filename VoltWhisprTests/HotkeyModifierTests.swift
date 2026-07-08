import XCTest
import AppKit
import Carbon.HIToolbox
@testable import VoltWhispr

final class HotkeyModifierTests: XCTestCase {
    func testControlOption() {
        let carbon = CarbonModifierTranslator.carbonModifiers(from: [.control, .option])
        XCTAssertEqual(carbon, UInt32(controlKey | optionKey))
    }
    func testCommandShift() {
        let carbon = CarbonModifierTranslator.carbonModifiers(from: [.command, .shift])
        XCTAssertEqual(carbon, UInt32(cmdKey | shiftKey))
    }
    func testNoModifiers() {
        XCTAssertEqual(CarbonModifierTranslator.carbonModifiers(from: []), 0)
    }
}
