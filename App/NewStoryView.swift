import StoryEngine
import SwiftUI

/// Paste a story; a language model on this Mac (MLX) splits it into scenes with subtitles and
/// picture descriptions, and the new story opens ready for Draw Missing Pictures.
struct NewStoryView: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var story = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Story from Text").font(.title2.bold())
            Text("""
                Paste a short story in any language. \(StoryWriter.modelName) runs on this Mac through MLX and \
                splits it into scenes: a subtitle and a picture description for each. The first time, the \
                model downloads once (about 4 GB). The story is saved to Documents → Story Studio.
                """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $story)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6).fill(.background.secondary))
                .overlay(alignment: .topLeading) {
                    if story.isEmpty {
                        Text("Once upon a time…")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .disabled(model.writingStatus != nil)

            HStack {
                if let status = model.writingStatus {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button("Cancel") {
                    model.cancelWriting()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Make Scenes") { model.makeStory(from: story) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(story.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.writingStatus != nil)
            }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }
}
