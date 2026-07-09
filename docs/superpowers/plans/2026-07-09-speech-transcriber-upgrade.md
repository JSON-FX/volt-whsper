# ASR Upgrade (SpeechTranscriber + Custom Vocabulary) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the legacy `SFSpeechRecognizer` engine with macOS 26's on-device `SpeechAnalyzer`/`SpeechTranscriber`, and let the user supply a custom vocabulary that biases recognition and informs cleanup — fixing domain-term mis-transcription (`FI, NO, UK, DE, CA` → `FINOUKDENCA`, `downstream` → `dungeon`).

**Architecture:** New `SpeechTranscriberEngine` conforms to the existing `SpeechDictating` protocol, so `DictationController`, the waveform pill, and all 29 tests are unaffected. Audio flows mic → tap → format-convert → `AnalyzerInput` → `AsyncStream` → `SpeechAnalyzer`; results stream back via `transcriber.results`. A custom-vocabulary list (in `AppSettings`) feeds both `AnalysisContext.contextualStrings` and the cleanup prompt.

**Tech Stack:** Swift 6, SwiftUI, AVFoundation, Speech framework (macOS 26 `SpeechAnalyzer`/`SpeechTranscriber`/`AssetInventory`), XcodeGen, XCTest.

## Global Constraints

- **Platform floor:** macOS 26.0 (`@available(macOS 26.0, *)`); deployment target already set in `project.yml`.
- **On-device only:** audio must never leave the Mac. `AssetInventory` model *download* (of the model, not audio) is the only network use, one-time.
- **Protocol stability:** do NOT change the `SpeechDictating` protocol signatures. New engine conforms to it as-is.
- **Keep tests green:** all 29 existing tests must pass at every task boundary.
- **Build/test commands (run in `/Users/jsonse/Documents/development/volt-whispr`, branch `feat/v1-implementation`):**
  - After adding/removing any `.swift` file: `xcodegen generate`
  - Tests: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
  - Ad-hoc launch build: `xcodebuild build -scheme VoltWhispr -destination 'platform=macOS' -configuration Debug CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES`
- **Debug logging:** the temporary `AppLog` (`/tmp/voltwhispr-debug.log`) stays through this feature (used to measure accuracy) and is stripped in the final task.
- **Verified Speech API surface** (from macOS 26.5 SDK `.swiftinterface`, all `@available(macOS 26.0, *)`):
  - `actor SpeechAnalyzer`: `init(modules: [any SpeechModule], options: Options? = nil)`, `func start(inputSequence:) async throws`, `func finalizeAndFinishThroughEndOfInput() async throws`, `func cancelAndFinishNow() async`, `func setContext(_ AnalysisContext) async throws`, `static func bestAvailableAudioFormat(compatibleWith: [any SpeechModule]) async -> AVAudioFormat?`
  - `class SpeechTranscriber: SpeechModule`: `init(locale: Locale, preset: Preset)`; presets `.transcription`, `.progressiveTranscription`; `var results: some Sendable & AsyncSequence<Result, any Error>`; `static var isAvailable: Bool`; `static var supportedLocales: [Locale] { get async }`; `static var installedLocales: [Locale] { get async }`
  - `SpeechTranscriber.Result`: `var text: AttributedString`, `var isFinal: Bool` (via `SpeechModuleResult` extension), `let range: CMTimeRange`, `let alternatives: [AttributedString]`
  - `struct AnalyzerInput`: `init(buffer: AVAudioPCMBuffer)`
  - `final class AnalysisContext`: `init()`, `var contextualStrings: [ContextualStringsTag: [String]]`, tag `.general`
  - `class AssetInventory`: `static func status(forModules: [any SpeechModule]) async -> Status` (`.unsupported`/`.supported`/`.downloading`/`.installed`), `static func assetInstallationRequest(supporting: [any SpeechModule]) async throws -> AssetInstallationRequest?`, `static func reserve(locale: Locale) async throws -> Bool`
  - `class AssetInstallationRequest`: `func downloadAndInstall() async throws`, `var progress: Progress`
  - Extract plain text with `String(result.text.characters)`.

---

## Task 1: Custom-vocabulary storage + parser

**Files:**
- Create: `VoltWhispr/Vocabulary.swift`
- Modify: `VoltWhispr/AppSettings.swift` (add persisted `customVocabularyRaw` + computed `vocabularyTerms`)
- Test: `VoltWhisprTests/VocabularyTests.swift`

**Interfaces:**
- Produces: `enum Vocabulary { static func terms(from raw: String) -> [String] }` — splits on newlines/commas, trims, drops empties, de-dupes (case-insensitively, preserving first spelling). `AppSettings.customVocabularyRaw: String` (persisted, key `"customVocabulary"`) and `AppSettings.vocabularyTerms: [String]` (== `Vocabulary.terms(from: customVocabularyRaw)`).

- [ ] **Step 1: Write the failing test**

```swift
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
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/VocabularyTests`
Expected: FAIL (compile error — `Vocabulary` / `customVocabularyRaw` undefined). Add the test file to the target with `xcodegen generate` first if needed.

- [ ] **Step 3: Create `Vocabulary.swift`**

```swift
import Foundation

/// Parses the user's raw custom-vocabulary text into clean terms. Terms bias
/// the speech recognizer (contextual strings) and inform cleanup. Pure so it
/// is trivially testable.
enum Vocabulary {
    static func terms(from raw: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for chunk in raw.split(whereSeparator: { $0 == "\n" || $0 == "," }) {
            let term = chunk.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty else { continue }
            let key = term.lowercased()
            if seen.insert(key).inserted { result.append(term) }
        }
        return result
    }
}
```

- [ ] **Step 4: Extend `AppSettings`**

Add to the `Key` enum: `static let vocabulary = "customVocabulary"`.
Add the stored property (mirror the `claudeModels` pattern):

```swift
    @Published var customVocabularyRaw: String {
        didSet { defaults.set(customVocabularyRaw, forKey: Key.vocabulary) }
    }

    /// Cleaned custom-vocabulary terms derived from `customVocabularyRaw`.
    var vocabularyTerms: [String] { Vocabulary.terms(from: customVocabularyRaw) }
```

In `init(defaults:)`, after the `claudeModels` load, add:

```swift
        self.customVocabularyRaw = defaults.string(forKey: Key.vocabulary) ?? ""
```

- [ ] **Step 5: Regenerate + run tests**

Run: `xcodegen generate && xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/VocabularyTests`
Expected: PASS (3 tests).

- [ ] **Step 6: Commit**

```bash
git add VoltWhispr/Vocabulary.swift VoltWhispr/AppSettings.swift VoltWhisprTests/VocabularyTests.swift project.yml
git commit -m "feat: custom-vocabulary storage and parser"
```

---

## Task 2: Feed vocabulary into the cleanup prompt

**Files:**
- Modify: `VoltWhispr/CleanupProvider.swift` (add `CleanupPrompt.vocabularyClause`)
- Modify: `VoltWhispr/ClaudeCleanupService.swift` (accept + apply vocabulary)
- Modify: `VoltWhispr/AppleIntelligenceCleanupService.swift` (accept + apply vocabulary)
- Modify: `VoltWhispr/DictationController.swift` (pass `settings.vocabularyTerms` when building providers)
- Modify: `VoltWhispr/DictationApp.swift` and `VoltWhisprTests/DictationControllerTests.swift` (provider factory signature gains `[String]`)
- Test: `VoltWhisprTests/CleanupPromptTests.swift`

**Interfaces:**
- Produces: `CleanupPrompt.vocabularyClause(_ terms: [String]) -> String` (empty string when no terms; otherwise a clause listing them). Provider factories become `(_ apiKey: String, _ model: String, _ vocabulary: [String]) -> CleanupProvider` and `(_ vocabulary: [String]) -> CleanupProvider`.
- Consumes: `AppSettings.vocabularyTerms` (Task 1).

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
@testable import VoltWhispr

final class CleanupPromptTests: XCTestCase {
    func testVocabularyClauseEmptyWhenNoTerms() {
        XCTAssertEqual(CleanupPrompt.vocabularyClause([]), "")
    }

    func testVocabularyClauseListsTerms() {
        let clause = CleanupPrompt.vocabularyClause(["FI", "NO", "downstream registration"])
        XCTAssertTrue(clause.contains("FI"))
        XCTAssertTrue(clause.contains("downstream registration"))
        // It must instruct reconstruction, not mere presence.
        XCTAssertTrue(clause.lowercased().contains("terms"))
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodegen generate && xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/CleanupPromptTests`
Expected: FAIL (`vocabularyClause` undefined).

- [ ] **Step 3: Add `vocabularyClause` to `CleanupProvider.swift`**

Inside `enum CleanupPrompt`, add:

```swift
    /// An optional clause appended to the system prompt naming domain terms the
    /// speaker uses, so the model can reconstruct garbled speech-to-text of them
    /// (e.g. "FINOUKDENCA" → "FI, NO, UK, DE, CA"). Empty when there are no terms.
    static func vocabularyClause(_ terms: [String]) -> String {
        guard !terms.isEmpty else { return "" }
        let list = terms.joined(separator: ", ")
        return "\n\nThe speaker uses these domain terms; if you see a garbled or "
            + "run-together version of one, reconstruct it exactly: \(list)."
    }
```

- [ ] **Step 4: Apply the clause in both services**

In `ClaudeCleanupService` add a stored `let vocabulary: [String]` with `init(apiKey:model:vocabulary: [String] = [])`, and build the system prompt as `CleanupPrompt.system + CleanupPrompt.vocabularyClause(vocabulary)` where it currently uses `CleanupPrompt.system`.

In `AppleIntelligenceCleanupService` add `let vocabulary: [String]` (default `[]`) and append `CleanupPrompt.vocabularyClause(vocabulary)` to `instructions` when constructing the `LanguageModelSession(instructions:)`.

- [ ] **Step 5: Thread vocabulary through the provider factories**

In `DictationController`, change the stored factory types to:

```swift
    private let appleProvider: (_ vocabulary: [String]) -> CleanupProvider
    private let claudeProvider: (_ apiKey: String, _ model: String, _ vocabulary: [String]) -> CleanupProvider
```

Update `cleanup(_:)` call sites to pass `settings.vocabularyTerms`:
`appleProvider(settings.vocabularyTerms)`, `claudeProvider(key, settings.claudeModelID, settings.vocabularyTerms)`.

In `DictationApp.swift`, update the real factories to accept and forward the vocabulary argument to the service inits.

In `DictationControllerTests.makeController`, update the closures to the new arity:
`appleProvider: { _ in apple }`, `claudeProvider: { _, _, _ in claude }`.

- [ ] **Step 6: Run the full suite**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: PASS (34 tests: 29 baseline + 3 vocabulary + 2 prompt). Fix any compile mismatches in the factory arity.

- [ ] **Step 7: Commit**

```bash
git add -A
git commit -m "feat: feed custom vocabulary into cleanup prompt"
```

---

## Task 3: SpeechModelProvisioner (asset availability + download)

**Files:**
- Create: `VoltWhispr/SpeechModelProvisioner.swift`
- Test: `VoltWhisprTests/SpeechModelProvisionerTests.swift`

**Interfaces:**
- Produces:
  - `protocol SpeechAssetInventory { func status(for modules: [any SpeechModule]) async -> AssetInventory.Status; func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling? }`
  - `protocol SpeechAssetInstalling { func downloadAndInstall() async throws }`
  - `struct SpeechModelProvisioner { init(inventory: SpeechAssetInventory = SystemSpeechAssetInventory()); func ensureInstalled(for modules: [any SpeechModule]) async throws }`
  - `enum ProvisionError: Error, Equatable { case unsupported; case downloadFailed(String) }`
- Behavior: `.installed` → return; `.supported`/`.downloading` → run install request; `.unsupported` or nil request → throw `.unsupported`; a thrown install error → `.downloadFailed`.

- [ ] **Step 1: Write the failing test**

```swift
import XCTest
import Speech
@testable import VoltWhispr

final class SpeechModelProvisionerTests: XCTestCase {
    final class MockInventory: SpeechAssetInventory {
        var statusToReturn: AssetInventory.Status
        var installer: MockInstaller?
        init(_ s: AssetInventory.Status, installer: MockInstaller? = nil) {
            self.statusToReturn = s; self.installer = installer
        }
        func status(for modules: [any SpeechModule]) async -> AssetInventory.Status { statusToReturn }
        func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling? { installer }
    }
    final class MockInstaller: SpeechAssetInstalling {
        private(set) var installed = false
        var error: Error?
        func downloadAndInstall() async throws { if let error { throw error }; installed = true }
    }

    func testInstalledSkipsDownload() async throws {
        let inv = MockInventory(.installed, installer: MockInstaller())
        try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: [])
        XCTAssertFalse(inv.installer!.installed)  // no download needed
    }

    func testSupportedTriggersDownload() async throws {
        let installer = MockInstaller()
        let inv = MockInventory(.supported, installer: installer)
        try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: [])
        XCTAssertTrue(installer.installed)
    }

    func testUnsupportedThrows() async {
        let inv = MockInventory(.unsupported)
        do { try await SpeechModelProvisioner(inventory: inv).ensureInstalled(for: []); XCTFail() }
        catch { XCTAssertEqual(error as? ProvisionError, .unsupported) }
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodegen generate && xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/SpeechModelProvisionerTests`
Expected: FAIL (types undefined).

- [ ] **Step 3: Create `SpeechModelProvisioner.swift`**

```swift
import Foundation
import Speech

enum ProvisionError: Error, Equatable {
    case unsupported
    case downloadFailed(String)
}

/// Seam over `AssetInventory` so provisioning policy is unit-testable.
protocol SpeechAssetInventory {
    func status(for modules: [any SpeechModule]) async -> AssetInventory.Status
    func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling?
}

protocol SpeechAssetInstalling {
    func downloadAndInstall() async throws
}

/// Production adapter backed by the real `AssetInventory`.
struct SystemSpeechAssetInventory: SpeechAssetInventory {
    func status(for modules: [any SpeechModule]) async -> AssetInventory.Status {
        await AssetInventory.status(forModules: modules)
    }
    func installationRequest(for modules: [any SpeechModule]) async throws -> SpeechAssetInstalling? {
        try await AssetInventory.assetInstallationRequest(supporting: modules)
    }
}

extension AssetInstallationRequest: SpeechAssetInstalling {}

/// Ensures the on-device speech model for the given modules is installed,
/// downloading it once if the OS supports it but hasn't fetched it yet.
struct SpeechModelProvisioner {
    let inventory: SpeechAssetInventory
    init(inventory: SpeechAssetInventory = SystemSpeechAssetInventory()) { self.inventory = inventory }

    func ensureInstalled(for modules: [any SpeechModule]) async throws {
        switch await inventory.status(for: modules) {
        case .installed:
            return
        case .supported, .downloading:
            guard let request = try? await inventory.installationRequest(for: modules),
                  let request else { throw ProvisionError.unsupported }
            do { try await request.downloadAndInstall() }
            catch { throw ProvisionError.downloadFailed(error.localizedDescription) }
        case .unsupported:
            throw ProvisionError.unsupported
        @unknown default:
            throw ProvisionError.unsupported
        }
    }
}
```

- [ ] **Step 4: Run tests**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/SpeechModelProvisionerTests`
Expected: PASS (3 tests). If `AssetInventory.Status` is not `Equatable` in a `switch`, it is `Comparable` per the SDK, so the `switch` compiles; keep the `@unknown default`.

- [ ] **Step 5: Commit**

```bash
git add VoltWhispr/SpeechModelProvisioner.swift VoltWhisprTests/SpeechModelProvisionerTests.swift project.yml
git commit -m "feat: on-device speech model provisioning via AssetInventory"
```

---

## Task 4: SpeechTranscriberEngine (the new engine)

**Files:**
- Create: `VoltWhispr/SpeechTranscriberEngine.swift`
- Create: `VoltWhispr/BufferConverter.swift`
- Test: `VoltWhisprTests/BufferConverterTests.swift`

**Interfaces:**
- Produces: `final class SpeechTranscriberEngine: SpeechDictating` with `enum EngineError: Error { case notAvailable; case localeUnsupported; case modelDownloadFailed(String); case recognitionFailed(String) }`, plus `func prepare() async throws` (provision + cache format) and `var audioLevelHandler`. Conforms to the unchanged `SpeechDictating` (`requestPermissions`/`startRecording`/`finishRecording`/`audioLevelHandler`).
- Consumes: `SpeechModelProvisioner` (Task 3), `AppSettings.vocabularyTerms` via an injected `vocabulary: @escaping () -> [String]`.

> **Implementation note (brand-new API):** the exact `SpeechAnalyzer` start/finalize orchestration must be confirmed against the compiler — treat the code below as the verified-signature skeleton and adjust wiring (not signatures) until it builds. Apple's `SwiftTranscriptionSampleApp` is the reference pattern. Because this engine needs real audio + model, its gate is **build + live smoke test**, not unit tests; the unit-testable `BufferConverter` is split out.

- [ ] **Step 1: Write the failing test (BufferConverter)**

```swift
import XCTest
import AVFoundation
@testable import VoltWhispr

final class BufferConverterTests: XCTestCase {
    private func buffer(sampleRate: Double, frames: Int) -> AVAudioPCMBuffer {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { buf.floatChannelData![0][i] = sinf(Float(i) * 0.05) }
        return buf
    }

    func testConvertsSampleRateToTarget() throws {
        let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let converter = BufferConverter()
        let out = try converter.convert(buffer(sampleRate: 48000, frames: 4800), to: target)
        XCTAssertEqual(out.format.sampleRate, 16000)
        XCTAssertGreaterThan(out.frameLength, 0)
    }

    func testPassthroughWhenFormatsMatch() throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let input = buffer(sampleRate: 16000, frames: 1600)
        let out = try BufferConverter().convert(input, to: fmt)
        XCTAssertEqual(out.frameLength, input.frameLength)
    }
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodegen generate && xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/BufferConverterTests`
Expected: FAIL (`BufferConverter` undefined).

- [ ] **Step 3: Create `BufferConverter.swift`**

```swift
import AVFoundation

/// Converts captured mic buffers to the format `SpeechAnalyzer` wants
/// (`bestAvailableAudioFormat`). Reuses one `AVAudioConverter` per output
/// format. Passes through untouched when the input already matches.
final class BufferConverter {
    enum ConvertError: Error { case couldNotCreateConverter, couldNotCreateOutputBuffer, conversionFailed(String) }

    private var converter: AVAudioConverter?
    private var lastOutputFormat: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer, to outputFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let inputFormat = buffer.format
        if inputFormat == outputFormat { return buffer }

        if converter == nil || lastOutputFormat != outputFormat || converter?.inputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: outputFormat)
            lastOutputFormat = outputFormat
        }
        guard let converter else { throw ConvertError.couldNotCreateConverter }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw ConvertError.couldNotCreateOutputBuffer
        }

        var consumed = false
        var nsError: NSError?
        converter.convert(to: output, error: &nsError) { _, statusPtr in
            if consumed { statusPtr.pointee = .noDataNow; return nil }
            consumed = true
            statusPtr.pointee = .haveData
            return buffer
        }
        if let nsError { throw ConvertError.conversionFailed(nsError.localizedDescription) }
        return output
    }
}
```

- [ ] **Step 4: Run BufferConverter tests**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO -only-testing:VoltWhisprTests/BufferConverterTests`
Expected: PASS (2 tests).

- [ ] **Step 5: Create `SpeechTranscriberEngine.swift`**

```swift
import Foundation
import AVFoundation
import Speech

/// On-device dictation via macOS 26 SpeechAnalyzer/SpeechTranscriber. Audio
/// never leaves the Mac. Conforms to the same `SpeechDictating` seam the app
/// already depends on, so the controller/pill/tests are unchanged.
@MainActor
final class SpeechTranscriberEngine: @preconcurrency SpeechDictating, @unchecked Sendable {
    enum EngineError: Error {
        case notAvailable
        case notReady
        case localeUnsupported
        case modelDownloadFailed(String)
        case recognitionFailed(String)
    }

    private let audioEngine = AVAudioEngine()
    private let locale = Locale(identifier: "en-US")
    private let provisioner: SpeechModelProvisioner
    private let vocabulary: () -> [String]
    private let converter = BufferConverter()

    private var transcriber: SpeechTranscriber?
    private var analyzer: SpeechAnalyzer?
    private var analyzerFormat: AVAudioFormat?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var latestTranscript = ""

    var audioLevelHandler: (@Sendable (Float) -> Void)?

    init(provisioner: SpeechModelProvisioner = SpeechModelProvisioner(),
         vocabulary: @escaping () -> [String] = { [] }) {
        self.provisioner = provisioner
        self.vocabulary = vocabulary
    }

    func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { @Sendable s in c.resume(returning: s) }
        }
        guard speech == .authorized else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            AVCaptureDevice.requestAccess(for: .audio) { @Sendable g in c.resume(returning: g) }
        }
    }

    /// Provision the model and cache the analyzer format. Call once at launch
    /// (from the composition root) so the first `startRecording()` is fast.
    func prepare() async throws {
        guard SpeechTranscriber.isAvailable else { throw EngineError.notAvailable }
        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) else {
            throw EngineError.localeUnsupported
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        do { try await provisioner.ensureInstalled(for: [transcriber]) }
        catch { throw EngineError.modelDownloadFailed(String(describing: error)) }
        self.transcriber = transcriber
        self.analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        AppLog.trace("SpeechTranscriberEngine.prepare: format=\(String(describing: self.analyzerFormat))")
    }

    func startRecording() throws {
        latestTranscript = ""
        guard let transcriber, let analyzerFormat else {
            // prepare() hasn't completed yet; kick it and fail this attempt clearly.
            Task { try? await prepare() }
            throw EngineError.notReady
        }

        // Vocabulary → contextual strings.
        let context = AnalysisContext()
        let terms = vocabulary()
        if !terms.isEmpty { context.contextualStrings = [.general: terms] }

        // Audio → AnalyzerInput stream.
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputContinuation = continuation

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer

        let input = audioEngine.inputNode
        let tapFormat = input.outputFormat(forBus: 0)
        AppLog.trace("SpeechTranscriberEngine.start: tap sampleRate=\(tapFormat.sampleRate)")
        input.removeTap(onBus: 0)
        nonisolated(unsafe) let converter = self.converter
        nonisolated(unsafe) let cont = continuation
        let outFormat = analyzerFormat
        let levelHandler = audioLevelHandler
        input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { @Sendable buffer, _ in
            levelHandler?(rmsLevel(buffer))
            if let converted = try? converter.convert(buffer, to: outFormat) {
                cont.yield(AnalyzerInput(buffer: converted))
            }
        }
        audioEngine.prepare()
        try audioEngine.start()

        // Consume results.
        nonisolated(unsafe) let t = transcriber
        resultsTask = Task { [weak self] in
            do {
                for try await result in t.results {
                    let text = String(result.text.characters)
                    let isFinal = result.isFinal
                    await MainActor.run {
                        guard let self else { return }
                        if isFinal { self.latestTranscript += (self.latestTranscript.isEmpty ? "" : " ") + text }
                    }
                }
            } catch {
                AppLog.trace("SpeechTranscriberEngine results error: \(String(describing: error))")
            }
        }

        // Apply vocabulary context, then start analysis.
        Task {
            do {
                if !terms.isEmpty { try await analyzer.setContext(context) }
                try await analyzer.start(inputSequence: stream)
            } catch {
                AppLog.trace("SpeechTranscriberEngine analyzer start error: \(String(describing: error))")
            }
        }
    }

    func finishRecording() async throws -> String {
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        inputContinuation?.finish()
        inputContinuation = nil

        do { try await analyzer?.finalizeAndFinishThroughEndOfInput() }
        catch { AppLog.trace("finalize error: \(String(describing: error))") }

        // Let the results task drain the finalized results.
        await resultsTask?.value
        resultsTask = nil
        analyzer = nil

        let transcript = latestTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        AppLog.trace("SpeechTranscriberEngine.finish: len=\(transcript.count)")
        return transcript
    }
}

/// Normalized 0...1 loudness of a PCM buffer (RMS mapped from ~-50 dBFS...0).
/// File-private here so the render-thread tap can compute levels without
/// crossing into the engine's @MainActor isolation. The legacy engine has its
/// own file-private copy until Task 6 deletes it — two file-private copies do
/// not clash.
private func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channel = buffer.floatChannelData?[0] else { return 0 }
    let count = Int(buffer.frameLength)
    guard count > 0 else { return 0 }
    var sumSquares: Float = 0
    for i in 0..<count { sumSquares += channel[i] * channel[i] }
    let rms = (sumSquares / Float(count)).squareRoot()
    let db = 20 * log10f(max(rms, 1e-7))
    let clamped = min(0, max(-50, db))
    return (clamped + 50) / 50
}
```

> If the compiler rejects `analyzer.start(inputSequence:)` being called after `SpeechAnalyzer(modules:)`, switch to the convenience init `SpeechAnalyzer(inputSequence: stream, modules: [transcriber], analysisContext: context)` and drop the explicit `start`/`setContext`. Confirm whether `finishRecording` should `await` the results task before or after `finalize…`; the drain-after-finalize order above is the intended one. Remove the `setContext(_:)` no-op if unused after wiring settles.

- [ ] **Step 6: Regenerate + build (engine not yet wired in)**

Run: `xcodegen generate && xcodebuild build -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: BUILD SUCCEEDED. Iterate on the orchestration (per the notes) until it compiles. `SpeechDictationEngine` is still the wired engine, so the app is unaffected.

- [ ] **Step 7: Run full suite (must stay green)**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: PASS (39 tests: 37 + 2 BufferConverter).

- [ ] **Step 8: Commit**

```bash
git add VoltWhispr/SpeechTranscriberEngine.swift VoltWhispr/BufferConverter.swift VoltWhisprTests/BufferConverterTests.swift project.yml
git commit -m "feat: SpeechTranscriberEngine (macOS 26 on-device ASR) + buffer converter"
```

---

## Task 5: Custom-vocabulary settings UI

**Files:**
- Modify: `VoltWhispr/MenuBarView.swift`

**Interfaces:**
- Consumes: `AppSettings.customVocabularyRaw` (Task 1). No new types.

- [ ] **Step 1: Add the field to `settingsSection`**

After the API-key block, add:

```swift
        VStack(alignment: .leading, spacing: 4) {
            Text("Custom words & phrases").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $settings.customVocabularyRaw)
                .font(.callout)
                .frame(height: 56)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text("One per line — e.g. country codes, product names, jargon. Improves recognition of your terms.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
```

- [ ] **Step 2: Build + launch to verify the field persists**

Run: `xcodegen generate && xcodebuild build -scheme VoltWhispr -destination 'platform=macOS' -configuration Debug CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=YES CODE_SIGNING_ALLOWED=YES`
Then launch the built app, open the popover, type terms, reopen — confirm they persist (backed by `AppSettings`/UserDefaults).
Expected: BUILD SUCCEEDED; terms persist across popover open/close.

- [ ] **Step 3: Run full suite**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: PASS (39 tests).

- [ ] **Step 4: Commit**

```bash
git add VoltWhispr/MenuBarView.swift
git commit -m "feat: custom vocabulary settings field"
```

---

## Task 6: Swap the engine in the composition root + remove legacy

**Files:**
- Modify: `VoltWhispr/DictationApp.swift` (build `SpeechTranscriberEngine`, call `prepare()`, inject vocabulary)
- Modify: `VoltWhispr/DictationController.swift` (`message(for:)` error mapping → new engine's `EngineError`)
- Modify: `VoltWhisprTests/DictationControllerTests.swift` (`testEngineFinishErrorSurfacesError` → new error case)
- Delete: `VoltWhispr/SpeechDictationEngine.swift`

**Interfaces:**
- Consumes: `SpeechTranscriberEngine` (Task 4), `AppSettings.vocabularyTerms` (Task 1).

- [ ] **Step 1: Point the composition root at the new engine**

In `DictationApp.swift`, where `SpeechDictationEngine()` is constructed, replace with:

```swift
        let engine = SpeechTranscriberEngine(vocabulary: { settings.vocabularyTerms })
```

Keep the existing `engine.audioLevelHandler = { ... }` wiring. After building the controller (inside the `if !isRunningTests` block), warm up the model:

```swift
            Task { try? await engine.prepare() }
```

- [ ] **Step 2: Update the controller's error mapping**

In `DictationController.message(for:)`, replace the `SpeechDictationEngine.EngineError` cases with:

```swift
        case SpeechTranscriberEngine.EngineError.notAvailable:
            return "On-device speech recognition isn't available on this Mac."
        case SpeechTranscriberEngine.EngineError.notReady:
            return "The speech model is still preparing — try again in a moment."
        case SpeechTranscriberEngine.EngineError.localeUnsupported:
            return "Speech recognition for this language isn't supported."
        case SpeechTranscriberEngine.EngineError.modelDownloadFailed(let m):
            return "The speech model couldn't be downloaded — check your connection and try again. (\(m))"
        case SpeechTranscriberEngine.EngineError.recognitionFailed(let m):
            return "Speech recognition failed: \(m)"
```

- [ ] **Step 3: Update the finish-error test**

In `DictationControllerTests.testEngineFinishErrorSurfacesError`, change the injected error and assertion:

```swift
        speech.finishError = SpeechTranscriberEngine.EngineError.recognitionFailed("boom")
        // ...
        XCTAssertTrue(message.contains("Speech recognition failed"),
                      "message should surface the failure: \(message)")
```

- [ ] **Step 4: Delete the legacy engine + regenerate**

```bash
git rm VoltWhispr/SpeechDictationEngine.swift
xcodegen generate
```

Note: `rmsLevel(_:)` is already defined file-private in `SpeechTranscriberEngine.swift` (added in Task 4), so deleting `SpeechDictationEngine.swift` (and its own copy) is safe — no shared symbol to break.

- [ ] **Step 5: Full suite + launch**

Run: `xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: PASS (39 tests).
Then ad-hoc build + launch; confirm the app starts and the menu bar item appears.

- [ ] **Step 6: Commit**

```bash
git add -A
git commit -m "feat: use SpeechTranscriberEngine; remove legacy SFSpeechRecognizer engine"
```

---

## Task 7: Live accuracy validation, strip debug logging, final commit

**Files:**
- Modify: all files containing `AppLog.trace(...)` calls (`DictationController.swift`, `SpeechTranscriberEngine.swift`, `DictationApp.swift`)
- Delete: `VoltWhispr/AppLog.swift`

- [ ] **Step 1: Live accuracy re-test (before stripping logs)**

Ad-hoc build + launch. In Settings, enter the vocabulary:
`FI`, `NO`, `UK`, `DE`, `CA`, `SSH`, `hub and spoke`, `downstream registration` (one per line).
Dictate the original failing sentence: *"Here is a quick update on what's currently in progress: Guitar SSH keys for FI, NO, UK, DE, and CA repositories; hub and spoke downstream registration for FI, NO, UK, DE, and CA."*
Inspect `/tmp/voltwhispr-debug.log` for the raw transcript and confirm the region codes and "downstream" now transcribe correctly (or are reconstructed by cleanup). If accuracy is still poor on the raw transcript, record findings — WhisperKit (spec escalation path) becomes the follow-up.
Expected: raw transcript no longer collapses the codes into `FINOUKDENCA`; output matches intent.

- [ ] **Step 2: Remove all `AppLog.trace(...)` call sites**

Delete every line calling `AppLog.trace(...)` across the modified files. Then delete `VoltWhispr/AppLog.swift`.

- [ ] **Step 3: Regenerate + verify build and tests**

Run: `xcodegen generate && xcodebuild test -scheme VoltWhispr -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO`
Expected: PASS (39 tests), no reference-to-`AppLog` compile errors.

- [ ] **Step 4: Ad-hoc build + final smoke test**

Run the ad-hoc build; launch; do one dictation end-to-end (hotkey → speak → hotkey → ⌘V).
Expected: clean transcript on the clipboard; no `/tmp/voltwhispr-debug.log` writes.

- [ ] **Step 5: Commit**

```bash
git rm VoltWhispr/AppLog.swift
git add -A
git commit -m "chore: strip temporary debug logging after ASR accuracy validation"
```

---

## Self-review notes

- **Spec coverage:** engine swap (Tasks 4, 6) ✓; on-device + model download (Task 3, `prepare()`) ✓; custom vocabulary into recognition (Task 4 `contextualStrings`) and into cleanup prompt (Task 2) ✓; stable `SpeechDictating` protocol (Tasks 4/6 keep signatures) ✓; tests stay green (each task ends green) ✓; debug logging retained then stripped (Task 7) ✓; WhisperKit noted as escalation (Task 7 Step 1) ✓.
- **Known risk:** `SpeechAnalyzer` start/finalize orchestration (Task 4) is against a brand-new API and may need wiring adjustments to compile — flagged inline with the fallback init form and reference sample; gated on build + live test, not unit tests.
- **Type consistency:** provider factory arity change (Task 2) is applied in `DictationController`, `DictationApp`, and the test helper together; `EngineError` reference migration (Task 6) updates controller mapping + the one test that names it; `rmsLevel` ownership moves to the new engine before the legacy file is deleted.
