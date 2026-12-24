import AppKit
import StoryEngine
import SwiftUI

/// A quick set of emoji: click one to put it in the middle of the scene under the playhead,
/// or drag it onto the preview. Any other emoji comes from the system Character Viewer.
struct EmojiPickerView: View {
    @Environment(StudioModel.self) private var model
    @State private var typed = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.currentSceneIndex.map { "Emoji for Scene \($0 + 1)" } ?? "Emoji")
                .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(EmojiPalette.groups, id: \.name) { group in
                        Text(group.name).font(.caption).foregroundStyle(.secondary)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(34), spacing: 4), count: 8), spacing: 4) {
                            ForEach(group.emoji, id: \.self) { emoji in
                                Button { model.addSticker(emoji) } label: {
                                    Text(emoji).font(.system(size: 24)).frame(width: 34, height: 34)
                                }
                                .buttonStyle(.borderless)
                                .draggable(emoji)
                                .help("Click to add, or drag onto the preview")
                            }
                        }
                    }
                }
            }
            .frame(height: 300)

            Divider()
            HStack {
                TextField("Any emoji", text: $typed)
                    .frame(width: 110)
                    .onSubmit(addTyped)
                Button("Add", action: addTyped)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
                Button("All Emoji…", systemImage: "face.smiling") {
                    NSApp.orderFrontCharacterPalette(nil)
                }
                .help("Opens the Mac's Character Viewer (⌃⌘Space): pick an emoji into the field, or drag it onto the preview")
            }
            Text("Every emoji of the Mac (Apple Color Emoji) works. Drag one onto the preview to place it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 330)
    }

    private func addTyped() {
        model.addSticker(typed)
        typed = ""
    }
}

/// Frames around the emoji of the scene under the playhead. Drag to move, drag the corner to resize,
/// pinch or rotate on the trackpad. The change goes to the point at the playhead, or makes a new one there.
/// ⌥-drag moves the whole path.
struct StickerOverlay: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onTapGesture { model.selectedStickerID = nil }
                    .dropDestination(for: String.self) { items, location in
                        guard let text = items.first, geometry.size.width > 0, geometry.size.height > 0 else { return false }
                        model.addSticker(text, at: CGPoint(x: location.x / geometry.size.width,
                                                           y: 1 - location.y / geometry.size.height))
                        return true
                    }

                if !model.isPlaying, let index = model.currentSceneIndex,
                   let scene = model.project?.scenes[safe: index] {
                    let progress = model.stickerProgress(scene: index)
                    ForEach(scene.stickers) { sticker in
                        StickerHandle(sticker: sticker, value: sticker.value(at: progress), canvas: geometry.size,
                                      isSelected: sticker.id == model.selectedStickerID,
                                      hasKeyHere: model.stickerKeyAtPlayhead(sticker.id) != nil)
                    }
                }
            }
            .coordinateSpace(.named(StickerHandle.space))
        }
    }
}

private struct StickerHandle: View {
    static let space = "stickers"

    @Environment(StudioModel.self) private var model
    let sticker: SceneSticker
    let value: StickerKey
    let canvas: CGSize
    let isSelected: Bool
    let hasKeyHere: Bool

    @State private var moveStart: StickerKey?
    @State private var movesPath = false
    @State private var lastTranslation = CGSize.zero
    @State private var resizeStart: Double?
    @State private var gestureStart: StickerKey?

    private var side: CGFloat { max(CGFloat(value.size) * min(canvas.width, canvas.height), 14) }
    private var center: CGPoint { CGPoint(x: value.position.x * canvas.width, y: (1 - value.position.y) * canvas.height) }

    var body: some View {
        // The emoji itself is in the rendered preview; this is only its frame and grips.
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .overlay {
                Rectangle()
                    .strokeBorder(isSelected ? Color.accentColor : Color.white.opacity(0.6),
                                  style: StrokeStyle(lineWidth: isSelected ? 2 : 1, dash: hasKeyHere ? [] : [5, 3]))
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Circle()
                        .fill(Color.accentColor)
                        .overlay(Circle().stroke(.white, lineWidth: 1.5))
                        .frame(width: 12, height: 12)
                        .offset(x: 6, y: 6)
                        .gesture(resize)
                        .help("Drag to resize")
                }
            }
            .frame(width: side, height: side)
            .rotationEffect(.degrees(value.rotation))
            .position(center)
            .onTapGesture { model.selectedStickerID = sticker.id }
            .gesture(move)
            .simultaneousGesture(pinch)
            .simultaneousGesture(turn)
            .help("Drag to move: it changes the point at the playhead, or adds one there. ⌥-drag moves the whole path.")
    }

    private var move: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                if moveStart == nil {
                    moveStart = value
                    movesPath = NSEvent.modifierFlags.contains(.option)
                    lastTranslation = .zero
                    model.selectedStickerID = sticker.id
                }
                guard let start = moveStart, canvas.width > 0, canvas.height > 0 else { return }
                if movesPath {
                    let step = CGSize(width: drag.translation.width - lastTranslation.width,
                                      height: drag.translation.height - lastTranslation.height)
                    lastTranslation = drag.translation
                    model.moveStickerPath(sticker.id, by: CGVector(dx: step.width / canvas.width,
                                                                   dy: -step.height / canvas.height))
                } else {
                    let position = CGPoint(x: start.position.x + drag.translation.width / canvas.width,
                                           y: start.position.y - drag.translation.height / canvas.height)
                    model.setStickerValue(sticker.id) { $0.position = position }
                }
            }
            .onEnded { _ in moveStart = nil }
    }

    private var resize: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { drag in
                if resizeStart == nil { resizeStart = value.size }
                guard let start = resizeStart else { return }
                let from = hypot(drag.startLocation.x - center.x, drag.startLocation.y - center.y)
                let to = hypot(drag.location.x - center.x, drag.location.y - center.y)
                guard from > 1 else { return }
                let size = min(max(start * Double(to / from), 0.02), 2)
                model.setStickerValue(sticker.id) { $0.size = size }
            }
            .onEnded { _ in resizeStart = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { gesture in
                if gestureStart == nil { gestureStart = value }
                guard let start = gestureStart else { return }
                let size = min(max(start.size * Double(gesture.magnification), 0.02), 2)
                model.setStickerValue(sticker.id) { $0.size = size }
            }
            .onEnded { _ in gestureStart = nil }
    }

    private var turn: some Gesture {
        RotateGesture()
            .onChanged { gesture in
                if gestureStart == nil { gestureStart = value }
                guard let start = gestureStart else { return }
                let rotation = start.rotation + gesture.rotation.degrees
                model.setStickerValue(sticker.id) { $0.rotation = rotation }
            }
            .onEnded { _ in gestureStart = nil }
    }
}

/// The inspector part for emoji: the scene's emoji, the selected one's values at the playhead,
/// its points (start, the ones between, end) and ready-made motions.
struct StickerInspectorSections: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        if let index = model.currentSceneIndex, let scene = model.project?.scenes[safe: index] {
            Section {
                if scene.stickers.isEmpty {
                    Text("Click Emoji… above the preview, or drag an emoji onto the picture.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(scene.stickers) { sticker in
                    Button { model.selectedStickerID = sticker.id } label: {
                        HStack {
                            Text(sticker.emoji).font(.title2)
                            Text(sticker.keys.count == 1 ? "1 point, still" : "\(sticker.keys.count) points")
                                .foregroundStyle(.secondary)
                            Spacer()
                            if sticker.id == model.selectedStickerID {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Emoji · Scene \(index + 1)")
            }

            if let id = model.selectedStickerID, let sticker = scene.stickers.first(where: { $0.id == id }),
               let timing = model.timeline?.scenes[safe: index] {
                StickerEditor(sticker: sticker, progress: model.stickerProgress(scene: index), duration: timing.duration)
            }
        }
    }
}

private struct StickerEditor: View {
    @Environment(StudioModel.self) private var model
    let sticker: SceneSticker
    let progress: Double
    let duration: Double

    var body: some View {
        let value = sticker.value(at: progress)
        let keyHere = model.stickerKeyAtPlayhead(sticker.id)

        Section {
            slider("Left – right", value.position.x, 0...1, percent: true) { x in
                model.setStickerValue(sticker.id) { $0.position.x = x }
            }
            slider("Bottom – top", value.position.y, 0...1, percent: true) { y in
                model.setStickerValue(sticker.id) { $0.position.y = y }
            }
            slider("Size", value.size, 0.02...1, percent: true) { size in
                model.setStickerValue(sticker.id) { $0.size = size }
            }
            slider("Rotation", value.rotation, -360...360, percent: false) { rotation in
                model.setStickerValue(sticker.id) { $0.rotation = rotation }
            }
            slider("Opacity", value.opacity, 0...1, percent: true) { opacity in
                model.setStickerValue(sticker.id) { $0.opacity = opacity }
            }
        } header: {
            Text(String(format: "%@ at %.1f s", sticker.emoji, progress * duration))
        } footer: {
            Text(keyHere != nil
                 ? "These values are a point of the animation."
                 : "No point here yet: changing a value (or dragging the emoji) adds one at the playhead.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section("Points") {
            ForEach(Array(sticker.keys.enumerated()), id: \.offset) { offset, key in
                HStack {
                    Button {
                        model.goToStickerKey(sticker.id, at: offset)
                    } label: {
                        Label(name(of: offset), systemImage: offset == keyHere ? "diamond.fill" : "diamond")
                    }
                    .buttonStyle(.borderless)
                    .help("Move the playhead to this point")
                    Spacer()
                    TextField("s", value: Binding(
                        get: { key.time * duration },
                        set: { model.setStickerKeyTime(sticker.id, at: offset, seconds: $0) }
                    ), format: .number.precision(.fractionLength(1)))
                    .frame(width: 48)
                    .multilineTextAlignment(.trailing)
                    Text("s").foregroundStyle(.secondary)
                    Button("Delete point", systemImage: "minus.circle") {
                        model.removeStickerKey(sticker.id, at: offset)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(sticker.keys.count < 2)
                }
            }
            Button("Add Point at Playhead", systemImage: "plus.diamond") {
                model.addStickerKeyAtPlayhead(sticker.id)
            }
            .disabled(keyHere != nil)
        }

        Section("Motion") {
            Picker("Between points", selection: Binding(
                get: { sticker.curve },
                set: { curve in model.changeSticker(sticker.id) { $0.curve = curve } }
            )) {
                ForEach(StickerCurve.allCases) { Text($0.title).tag($0) }
            }
            Menu("Ready-made Motion") {
                ForEach(StickerPreset.allCases) { preset in
                    Button(preset.title) { model.applyStickerPreset(preset, to: sticker.id) }
                }
            }
            .help("Replaces the points with a ready animation that starts where the emoji is now")
            HStack {
                TextField("Emoji", text: Binding(
                    get: { sticker.emoji },
                    set: { text in
                        guard let last = text.last else { return }
                        model.changeSticker(sticker.id) { $0.emoji = String(last) }
                    }
                ))
                .frame(width: 60)
                Button("Delete Emoji", systemImage: "trash", role: .destructive) {
                    model.removeSticker(sticker.id)
                }
            }
        }
    }

    private func name(of index: Int) -> String {
        if sticker.keys.count == 1 { return "Only point" }
        if index == 0 { return "Start" }
        if index == sticker.keys.count - 1 { return "End" }
        return "Point \(index + 1)"
    }

    private func slider(_ title: String, _ value: Double, _ range: ClosedRange<Double>, percent: Bool,
                        set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 90, alignment: .leading)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: set), in: range)
            Text(percent ? "\(Int((value * 100).rounded()))%" : "\(Int(value.rounded()))°")
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }
}
