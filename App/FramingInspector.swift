import StoryEngine
import SwiftUI

/// Pick how a scene is cropped for each format: two frames (start and end of the camera move)
/// drawn over the picture, with everything that will be cut off dimmed.
struct FramingInspector: View {
    @Environment(StudioModel.self) private var model
    @State private var editsEnd = true

    var body: some View {
        @Bindable var model = model

        if let index = model.selectedIndex, let project = model.project, index < model.prepared.count,
           let framing = model.framing(forScene: index, format: model.previewFormat) {
            let prepared = model.prepared[index]
            let timing = model.timeline?.scenes[index]
            Form {
                Section {
                    Picker("Format", selection: $model.previewFormat) {
                        ForEach(OutputFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    Picker("Edit", selection: $editsEnd) {
                        Label("Start", systemImage: "circle").tag(false)
                        Label("End", systemImage: "circle.fill").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: editsEnd) { _, end in model.showScene(index, atEnd: end) }

                    FramingCanvas(image: prepared.image, framing: framing, editsEnd: editsEnd,
                                  aspect: model.previewFormat.aspect) { updated in
                        model.setFraming(updated, forScene: index, format: model.previewFormat)
                        model.showScene(index, atEnd: editsEnd)
                    }
                    .aspectRatio(prepared.pixelSize.width / prepared.pixelSize.height, contentMode: .fit)
                    .frame(maxWidth: .infinity)

                    Text("Drag the frame to move it, drag the corner to resize. The dimmed part is cut off in \(model.previewFormat.title).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button("Swap start and end") {
                            model.setFraming(CameraFraming(start: framing.end, end: framing.start),
                                             forScene: index, format: model.previewFormat)
                        }
                        Spacer()
                        Button("Automatic") {
                            model.setFraming(nil, forScene: index, format: model.previewFormat)
                        }
                        .disabled(!model.isFramingManual(forScene: index, format: model.previewFormat))
                    }
                } header: {
                    Text("Scene \(index + 1) framing")
                }

                Section("Length") {
                    let automatic = project.scenes[index].duration == nil
                    Toggle("Automatic (text or clip length)", isOn: Binding(
                        get: { automatic },
                        set: { model.setDuration($0 ? nil : timing?.duration, forScene: index) }
                    ))
                    if let timing {
                        Stepper(value: Binding(get: { timing.duration },
                                               set: { model.setDuration($0, forScene: index) }),
                                in: 1...60, step: 0.5) {
                            Text(String(format: "%.1f s", timing.duration)).monospacedDigit()
                        }
                        .disabled(automatic)
                    }
                }

                StickerInspectorSections()
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No scene selected", systemImage: "crop",
                                   description: Text("Click a picture in the list or on the timeline."))
        }
    }
}

private struct FramingCanvas: View {
    let image: CGImage
    let framing: CameraFraming
    let editsEnd: Bool
    /// Output width / height for the selected format.
    let aspect: CGFloat
    let onChange: (CameraFraming) -> Void

    @State private var dragStart: CGRect?
    private static let space = "framing"

    private var imageSize: CGSize { CGSize(width: image.width, height: image.height) }
    private var active: CGRect { editsEnd ? framing.end : framing.start }
    private var other: CGRect { editsEnd ? framing.start : framing.end }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let activeRect = viewRect(active, in: size)
            let otherRect = viewRect(other, in: size)

            ZStack(alignment: .topLeading) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: size.width, height: size.height)

                // Dim everything outside the frame being edited.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRect(activeRect)
                }
                .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Rectangle()
                    .stroke(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: otherRect.width, height: otherRect.height)
                    .offset(x: otherRect.minX, y: otherRect.minY)
                    .allowsHitTesting(false)

                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .overlay(Rectangle().stroke(Color.yellow, lineWidth: 2))
                    .overlay(alignment: .topLeading) {
                        Text(editsEnd ? "End" : "Start")
                            .font(.caption.bold())
                            .padding(3)
                            .background(.yellow)
                            .foregroundStyle(.black)
                    }
                    .frame(width: activeRect.width, height: activeRect.height)
                    .offset(x: activeRect.minX, y: activeRect.minY)
                    .gesture(moveGesture(in: size))

                Circle()
                    .fill(.yellow)
                    .frame(width: 14, height: 14)
                    .offset(x: activeRect.maxX - 7, y: activeRect.maxY - 7)
                    .gesture(resizeGesture(in: size))
            }
            .coordinateSpace(.named(Self.space))
        }
    }

    /// Normalized rect (origin bottom-left) → view rect (origin top-left).
    private func viewRect(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX * size.width, y: (1 - rect.maxY) * size.height,
               width: rect.width * size.width, height: rect.height * size.height)
    }

    private func moveGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let origin = dragStart ?? active
                if dragStart == nil { dragStart = origin }
                let center = CGPoint(x: origin.midX + value.translation.width / size.width,
                                     y: origin.midY - value.translation.height / size.height)
                commit(CameraPlanner.fittedRect(center: center, widthFraction: origin.width,
                                                imageSize: imageSize, aspect: aspect))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let origin = dragStart ?? active
                if dragStart == nil { dragStart = origin }
                // Resize around the centre, so the subject stays where it is.
                let width = origin.width + 2 * value.translation.width / size.width
                commit(CameraPlanner.fittedRect(center: CGPoint(x: origin.midX, y: origin.midY), widthFraction: width,
                                                imageSize: imageSize, aspect: aspect))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func commit(_ rect: CGRect) {
        onChange(editsEnd ? CameraFraming(start: framing.start, end: rect) : CameraFraming(start: rect, end: framing.end))
    }
}
