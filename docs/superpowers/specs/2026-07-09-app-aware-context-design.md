# Volt Whispr — App-Aware Context

**Date:** 2026-07-09
**Status:** Approved (design)
**Builds on:** the cleanup pipeline (`CleanupOptions`, both engines) and Accessibility permission (already granted for auto-paste).

## Problem / goal

Dictation cleanup has no idea *where* the text is going. If you're replying in a Slack thread that mentions "Jayson," the recipient "FINOUKDENCA" codes, or a product name, the model can't match those exact spellings or the app's tone — it only sees your raw words. Goal: when you dictate into an app you've approved, read the relevant on-screen text and feed it to cleanup so the output **matches the names, terms, and spellings already on screen** and a tone that fits the app.

## Decisions (from brainstorming)

1. **Opt-in allowlist.** Off by default; the user enables it per-app for apps they trust. An app is never read unless explicitly allowed.
2. **Follows the active engine, disclosed.** App-context is used on whichever cleanup engine is active — Apple Intelligence keeps it on-device, Claude sends it to the cloud (same as the dictation already does on that engine). A one-time disclosure explains this.
3. **Read scope = focused field + bounded thread.** The text field you're in, plus a capped amount of surrounding visible text (truncated to a budget) — not the whole window.
4. **Accessibility-only for v1.** Use the AX tree. If an app exposes nothing useful, silently skip app-context (fall back to normal cleanup). OCR is explicitly deferred.

## Architecture

At **stop time** (start of `stopAndClean`, right after `finishRecording`, while focus is still guaranteed in the target app and *before* the async cleanup call), synchronously read app-context, attach it to the cleanup request, and let the existing prompt pipeline use it. Everything is gated on the allowlist and the master toggle; any failure degrades to today's behavior.

```
stop recording → finishRecording() → (focus still in target app)
  read app-context IF settings.appContextEnabled:
    frontmost app (NSWorkspace) → bundleID in allowlist?
      no  → appContext = nil
      yes → AXAppContextReader reads focused-field value + bounded thread text
            → AppContext?  (nil if nothing useful)
  CleanupOptions(vocabulary:, style:, appContext:) → provider builds prompt
    → appContextClause injected → engine cleans (Apple local / Claude cloud)
    → clipboard + auto-paste as today
```

### Components (each small, one responsibility, testable)

- **`AppContext`** (value type, `Sendable`, `Equatable`):
  `appName: String`, `bundleID: String`, `focusedText: String`, `surroundingText: String`. Text fields already truncated to the budget.

- **`AppContextReading`** (protocol seam) + **`AXAppContextReader`** (production):
  `func readContext(allowlist: Set<String>) -> AppContext?`.
  Gets `NSWorkspace.shared.frontmostApplication` (bundle id + localized name). If its bundle id isn't in `allowlist`, returns `nil`. Otherwise builds an `AXUIElement` for that app (`AXUIElementCreateApplication(pid)`), reads the focused UI element (`kAXFocusedUIElementAttribute`) and its `kAXValueAttribute`/`kAXSelectedTextAttribute` for the field text, then does a **bounded** walk of the focused element's window (`kAXWindowAttribute` → `kAXChildrenAttribute`, capped element count and depth) collecting `kAXStaticText`/text-area values for the surrounding thread. Concatenates, trims, and truncates to a character budget (constant, e.g. ~2000 chars). Returns `nil` if the gathered text is empty/whitespace. The AX calls require `AXIsProcessTrusted()` (already granted); if false, returns `nil`. Bounded traversal (not a wall-clock timeout) keeps it from hanging on a huge tree. The protocol lets tests inject fake AX text.

- **Allowlist + toggle in `AppSettings`**: `appContextEnabled: Bool` (default `false`) and `appContextAllowlist: Set<String>` (bundle ids, default empty), both persisted (the set as an array in UserDefaults, mirroring `claudeModels`).

- **`CleanupOptions.appContext: AppContext?`**: one new optional field on the existing struct (composes with `vocabulary` + `style`).

- **`CleanupPrompt.appContextClause(_ ctx: AppContext?) -> String`**: `""` when nil; otherwise a clause instructing the model to use the context to match names/terms/spellings and fit the app's tone, and explicitly **not** to answer or quote it — only to inform the cleanup. Appended by both services after the style and vocabulary clauses.

- **Controller wiring**: inject `appContextReader: AppContextReading`. In `stopAndClean`, after a successful non-empty transcript and before calling `cleanup`, compute `let ctx = settings.appContextEnabled ? appContextReader.readContext(allowlist: settings.appContextAllowlist) : nil`, and thread it through `CleanupOptions`.

- **Settings UI** (`MenuBarView`): a master `Toggle("App-aware context")`; when on, an **"Allow context from the current app"** button (adds `NSWorkspace.frontmostApplication`'s bundle id + name to the allowlist), a removable list of allowed apps, and a one-time caption disclosing that on the Claude engine the read text is sent to the cloud.

## Privacy & engine

Off by default; only allowlisted apps are ever read; reading follows the active engine (Apple Intelligence = never leaves the Mac, Claude = sent to the cloud with the dictation), disclosed once in Settings. Sensitive apps are protected by simply never being added. The read text is bounded and used only to build the cleanup prompt — never stored in history (history keeps only the cleaned output, as today).

## Error handling

Every failure path degrades to today's behavior (clean with no app-context), never crashes, never blocks the paste: Accessibility not trusted → `nil`; frontmost app not allowlisted → `nil`; AX attribute reads fail or return empty → `nil`; oversized tree → bounded traversal returns what it gathered (or `nil`).

## Testing

- The **assembly/truncation** is a pure helper (e.g. `AppContext.make(appName:bundleID:focused:surrounding:budget:) -> AppContext?`) tested directly: text over budget → truncated fields; all-empty/whitespace → `nil`. The live `AXAppContextReader` (real AX calls + the trivial allowlist-membership check) is not unit-tested — it composes the pure helper with AX reads.
- Allowlist add/remove/persist round-trip in `AppSettings`.
- `appContextClause(nil) == ""`; a non-nil context yields a clause containing the app name and the context text and the "don't answer/quote it" instruction.
- Prompt composition: default `CleanupOptions` (nil appContext) leaves the prompt byte-identical to today (protects the existing `ClaudeCleanupServiceTests` assertion).
- Controller: uses context when `appContextEnabled` + allowlisted; skips (nil) when the toggle is off — via a mock `AppContextReading`.

## Scope / YAGNI

**In v1:** Accessibility-only reading, opt-in per-app allowlist, focused-field + bounded-thread scope, engine-follows-with-disclosure, injected into the existing cleanup prompt.

**Explicitly deferred:** OCR/screenshot fallback for weak-AX (Electron) apps; per-app *tone* presets (the model infers tone from app + thread; the global Cleanup style remains the override); any storage of captured context.
