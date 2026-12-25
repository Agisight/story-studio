import ImagePlayground
import StoryEngine
import SwiftUI

/// Apple's Image Playground window for the picture at the head of the queue. It opens filled in
/// with the description, the story's hero and style, the frame and the scene's picture; the person
/// looks at the result and confirms it there. Then the next picture of the queue opens.
struct ApplePictureSheet: ViewModifier {
    @Environment(StudioModel.self) private var model
    @State private var isPresented = false
    @State private var shown: PictureBrief?

    func body(content: Content) -> some View {
        content
            // A window of its own, so switching between a new picture and one built on a picture
            // doesn't rebuild the app's views.
            .background {
                Color.clear
                    .frame(width: 0, height: 0)
                    .modifier(PlaygroundWindow(isPresented: $isPresented, brief: shown,
                                               style: model.animation.playgroundStyle,
                                               onImage: { model.applePictureCreated($0) },
                                               onCancel: { model.applePictureCancelled() }))
            }
            .task(id: model.pictureQueue.current?.id) {
                guard let brief = model.pictureQueue.current else {
                    isPresented = false
                    return
                }
                // The previous window needs a moment to close before the next one opens.
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled else { return }
                shown = brief
                isPresented = true
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if model.pictureQueue.isActive { QueueBanner() }
            }
    }
}

private struct PlaygroundWindow: ViewModifier {
    @Binding var isPresented: Bool
    let brief: PictureBrief?
    let style: PlaygroundStyle
    let onImage: (URL) -> Void
    let onCancel: () -> Void

    private var concepts: [ImagePlaygroundConcept] {
        (brief?.concepts ?? []).map { concept in
            switch concept {
            case .text(let text): .text(text)
            case .extracted(let text, let title): .extracted(from: text, title: title)
            }
        }
    }

    /// The person's style first; the others stay one click away in the window.
    private var styles: [ImagePlaygroundStyle] {
        let all = ImagePlaygroundStyle.all
        return all.contains(style.value) ? all : [style.value] + all
    }

    func body(content: Content) -> some View {
        sized(window(content))
            .imagePlaygroundGenerationStyle(style.value, in: styles)
    }

    @ViewBuilder
    private func window(_ content: Content) -> some View {
        if let source = brief?.source {
            content.imagePlaygroundSheet(isPresented: $isPresented, concepts: concepts, sourceImageURL: source,
                                         onCompletion: onImage, onCancellation: onCancel)
        } else {
            content.imagePlaygroundSheet(isPresented: $isPresented, concepts: concepts, sourceImage: nil,
                                         onCompletion: onImage, onCancellation: onCancel)
        }
    }

    /// macOS 27 draws in the story's frame and can be told to change the picture rather than draw anew.
    /// Built with Xcode 27 only (Swift 6.4): older SDKs don't have these options.
    @ViewBuilder
    private func sized(_ view: some View) -> some View {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            view.imagePlaygroundOptions(options)
        } else {
            view
        }
        #else
        view
        #endif
    }

    #if compiler(>=6.4)
    @available(macOS 27.0, *)
    private var options: ImagePlaygroundOptions {
        var options = ImagePlaygroundOptions()
        guard let brief else { return options }
        options.sizeSpecification = .closest(to: brief.frame)
        options.creationStrategy = switch brief.strategy {
        case .automatic: .automatic
        case .edit: .editExisting
        case .new: .generateNew
        }
        return options
    }
    #endif
}

/// "Apple draws scene 3 of 6" over the window, and what to do once a window was closed without a picture.
private struct QueueBanner: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        let queue = model.pictureQueue
        HStack(spacing: 10) {
            Image(systemName: "sparkles.rectangle.stack").foregroundStyle(.orange)
            if queue.isPaused {
                Text("The window was closed. \(queue.total - queue.position) more scene(s) to draw.")
                Spacer()
                Button("Go On") { model.continueApplePictures() }
                    .buttonStyle(.borderedProminent)
                Button("Stop") { model.stopApplePictures() }
            } else {
                ProgressView().controlSize(.small)
                if let brief = queue.current {
                    Text(queue.total > 1
                         ? "Apple draws scene \(brief.sceneNumber): \(queue.position) of \(queue.total). Pick the picture in its window."
                         : "Apple draws scene \(brief.sceneNumber). Pick the picture in its window.")
                        .lineLimit(1)
                }
                Spacer()
                if queue.total > 1 { Button("Stop After This") { model.stopApplePictures() } }
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// The story's hero and picture style, typed by hand. Voice sets them too ("герой — рыжий кот в очках").
struct StoryLookButton: View {
    @Environment(StudioModel.self) private var model
    @State private var isShown = false

    var body: some View {
        Button("Hero and Style", systemImage: "person.crop.artframe") { isShown.toggle() }
            .disabled(model.project == nil)
            .help("The hero and the look every picture of this story is drawn with, so they change less between scenes")
            .popover(isPresented: $isShown, arrowEdge: .bottom) {
                Form {
                    TextField("Hero", text: Binding(get: { model.project?.look.hero ?? "" },
                                                    set: { model.setLook(hero: $0) }),
                              prompt: Text("a small red fox with a green scarf"), axis: .vertical)
                        .lineLimit(1...3)
                    TextField("Style", text: Binding(get: { model.project?.look.style ?? "" },
                                                     set: { model.setLook(style: $0) }),
                              prompt: Text(model.animation.styleHint.isEmpty ? "soft watercolor, warm light"
                                           : model.animation.styleHint), axis: .vertical)
                        .lineLimit(1...3)
                    Text("Both go into every picture Apple draws for this story. Any language; English works best.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .formStyle(.grouped)
                .frame(width: 360)
            }
    }
}
