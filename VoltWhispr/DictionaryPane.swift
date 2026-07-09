import SwiftUI

/// The Dashboard's "Dictionary" page — the custom words and phrases that used
/// to live as a cramped text box inside Settings. Same storage as before
/// (`AppSettings.customVocabularyRaw`, parsed by `Vocabulary.terms`), just a
/// far better surface for it: type or paste to add, and every term becomes a
/// removable chip. Because it edits the same string, `vocabularyTerms` and all
/// existing tests are untouched.
struct DictionaryPane: View {
    @EnvironmentObject var settings: AppSettings
    @State private var draft = ""
    @FocusState private var addFocused: Bool

    private var terms: [String] { Vocabulary.terms(from: settings.customVocabularyRaw) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                masthead
                addField
                if terms.isEmpty {
                    emptyState
                } else {
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(terms, id: \.self) { term in
                            TermChip(term: term) { remove(term) }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: 680, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    // MARK: Masthead

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow("Dictionary")
            Text("Your words")
                .font(.voltDisplay(28))
            Text("Names, jargon, and product terms Volt Whispr should transcribe the way you spell them. \(terms.count) \(terms.count == 1 ? "term" : "terms").")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Add

    private var addField: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
            TextField("Add a word or phrase", text: $draft)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($addFocused)
                .onSubmit(commitDraft)
            if !draft.isEmpty {
                Button("Add", action: commitDraft)
                    .buttonStyle(.borderedProminent)
                    .tint(Volt.accent)
                    .controlSize(.small)
            }
        }
        .cardSurface(padding: 12)
        .onTapGesture { addFocused = true }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No custom words yet.")
                .font(.body).fontWeight(.medium)
            Text("Add names, jargon, and product terms — or paste a list, one per line — so they come out spelled right.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
    }

    // MARK: Mutations (edit the shared raw string; re-normalized to one-per-line)

    /// Accepts a single term or a pasted list (commas / newlines) and adds any
    /// that are new, reusing the same parser the recognizer uses.
    private func commitDraft() {
        let added = Vocabulary.terms(from: draft)
        guard !added.isEmpty else { draft = ""; return }
        var result = terms
        for term in added where !result.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame }) {
            result.append(term)
        }
        settings.customVocabularyRaw = result.joined(separator: "\n")
        draft = ""
        addFocused = true
    }

    private func remove(_ term: String) {
        settings.customVocabularyRaw = terms
            .filter { $0.caseInsensitiveCompare(term) != .orderedSame }
            .joined(separator: "\n")
    }
}

/// One vocabulary term as a removable chip. The ✕ fades in on hover.
private struct TermChip: View {
    let term: String
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(term)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(hovering ? 1 : 0)
            .help("Remove")
        }
        .padding(.leading, 12)
        .padding(.trailing, hovering ? 8 : 12)
        .padding(.vertical, 7)
        .background(
            Capsule(style: .continuous)
                .fill(hovering ? Volt.accentSoft : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(hovering ? Volt.accent.opacity(0.4) : Volt.hairline.opacity(0.7), lineWidth: 1)
        )
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
