import StoryEngine
import SwiftUI

/// Which languages the story is exported in, and every scene's text in each of them, editable.
/// Translations come from Apple Translate on this Mac; a fixed line stays as it is.
struct LanguagesView: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var shown: String?

    private var languages: [String] { model.project?.languages ?? [] }
    private var candidates: [StoryLanguage] {
        StoryLanguage.common.filter { $0.code != model.sourceLanguage }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Languages").font(.title2.bold())
            Text("""
                The story is written in \(StoryLanguage(code: model.sourceLanguage).name). Every language you tick \
                gets its own video with translated subtitles and, with Narration on, a voice. Translation runs \
                on this Mac with Apple Translate; you can correct any line below.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 6) {
                ForEach(candidates) { language in
                    Toggle(language.name, isOn: Binding(
                        get: { languages.contains(language.code) },
                        set: { model.setLanguage(language.code, included: $0) }
                    ))
                }
            }

            if !languages.isEmpty {
                Divider()
                HStack {
                    Picker("Edit", selection: $shown) {
                        ForEach(languages, id: \.self) { code in
                            Text(StoryLanguage(code: code).name).tag(String?.some(code))
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 480)
                    Spacer()
                    if let code = shown {
                        if let status = model.translating[code] {
                            ProgressView().controlSize(.small)
                            Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        } else {
                            Button("Translate Missing") { model.translate(to: code) }
                        }
                    }
                }
                if let code = shown {
                    TranslationTable(language: code)
                }
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: languages.isEmpty ? 320 : 620)
        .onAppear { shown = shown ?? languages.first }
        .onChange(of: languages) { _, codes in
            if shown == nil || !codes.contains(shown!) { shown = codes.last }
        }
    }
}

/// Original text on the left, its translation on the right, one row per scene.
private struct TranslationTable: View {
    @Environment(StudioModel.self) private var model
    let language: String

    var body: some View {
        ScrollView {
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(Array((model.project?.scenes ?? []).enumerated()), id: \.element.id) { index, scene in
                    GridRow {
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(scene.text.isEmpty ? "—" : scene.text)
                            .font(.callout)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        TextField("Translation", text: Binding(
                            get: { scene.translations[language] ?? "" },
                            set: { model.setTranslation($0, language: language, forScene: index) }
                        ), axis: .vertical)
                        .lineLimit(1...5)
                        .frame(maxWidth: .infinity)
                    }
                    Divider()
                }
            }
            .padding(.trailing, 8)
        }
    }
}
