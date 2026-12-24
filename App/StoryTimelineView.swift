import StoryEngine
import SwiftUI

/// Editing timeline: scenes on two alternating lanes (so transitions show as overlaps), subtitle cues,
/// a playhead you can drag, and scene ends you can drag to change length.
struct StoryTimelineView: View {
    @Environment(StudioModel.self) private var model
    @State private var zoom: Double = 1
    @State private var resizing: (index: Int, duration: Double)?

    private let rulerHeight: CGFloat = 22
    private let laneHeight: CGFloat = 46
    private let cueHeight: CGFloat = 24

    var body: some View {
        VStack(spacing: 6) {
            transport
            if let timeline = model.timeline, let project = model.project, timeline.duration > 0 {
                GeometryReader { geometry in
                    let pointsPerSecond = max(geometry.size.width / timeline.duration, 20) * zoom
                    ScrollView(.horizontal) {
                        tracks(timeline: timeline, project: project, pointsPerSecond: pointsPerSecond)
                            .frame(width: timeline.duration * pointsPerSecond, alignment: .topLeading)
                    }
                }
                .frame(height: rulerHeight + laneHeight * 2 + cueHeight + 12)
            }
        }
    }

    private var transport: some View {
        HStack {
            Button {
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20)
            }
            .help("Play / pause the preview")
            .disabled(!model.isReady)

            Text("\(timeString(model.previewTime)) / \(timeString(model.timeline?.duration ?? 0))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 150, alignment: .leading)
            Spacer(minLength: 0)
            Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary)
            Slider(value: $zoom, in: 1...6).frame(width: 120)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary)
        }
    }

    private func tracks(timeline: Timeline, project: StoryProject, pointsPerSecond: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ruler(duration: timeline.duration, pointsPerSecond: pointsPerSecond)
                .gesture(scrubGesture(pointsPerSecond: pointsPerSecond, duration: timeline.duration))

            ForEach(Array(timeline.scenes.enumerated()), id: \.offset) { index, timed in
                sceneBlock(index: index, timed: timed, scene: project.scenes[index], pointsPerSecond: pointsPerSecond)
                    .offset(x: timed.start * pointsPerSecond,
                            y: rulerHeight + CGFloat(index % 2) * laneHeight)
            }

            ForEach(Array(timeline.cues.enumerated()), id: \.offset) { _, cue in
                Text(cue.text)
                    .font(.caption2)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(width: max((cue.end - cue.start) * pointsPerSecond - 2, 2), height: cueHeight - 4,
                           alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.2)))
                    .clipped()
                    .offset(x: cue.start * pointsPerSecond, y: rulerHeight + laneHeight * 2 + 4)
                    .help(cue.text)
            }

            Rectangle()
                .fill(Color.red)
                .frame(width: 2, height: rulerHeight + laneHeight * 2 + cueHeight + 4)
                .offset(x: min(model.previewTime, timeline.duration) * pointsPerSecond - 1)
                .allowsHitTesting(false)
        }
    }

    private func ruler(duration: Double, pointsPerSecond: CGFloat) -> some View {
        Canvas { context, size in
            let step: Double = pointsPerSecond > 60 ? 1 : (pointsPerSecond > 15 ? 5 : 10)
            var second = 0.0
            while second <= duration {
                let x = second * pointsPerSecond
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height - 6)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(.secondary))
                context.draw(Text(timeString(second, short: true)).font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 3, y: 2), anchor: .topLeading)
                second += step
            }
        }
        .frame(height: rulerHeight)
        .contentShape(Rectangle())
    }

    private func sceneBlock(index: Int, timed: TimelineScene, scene: StoryScene, pointsPerSecond: CGFloat) -> some View {
        let duration = resizing?.index == index ? resizing!.duration : timed.duration
        let width = max(duration * pointsPerSecond, 8)
        let isSelected = scene.id == model.selectedSceneID

        return ZStack(alignment: .topLeading) {
            if index < model.prepared.count {
                Image(decorative: model.prepared[index].thumbnail, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: width, height: laneHeight - 6)
                    .clipped()
                    .opacity(0.85)
            }
            // The incoming transition.
            if timed.transitionDuration > 0 {
                LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: timed.transitionDuration * pointsPerSecond, height: laneHeight - 6)
            }
            HStack(spacing: 3) {
                Text("\(index + 1)").font(.caption.bold())
                if scene.activeClip != nil { Image(systemName: "film").font(.caption2) }
            }
            .padding(3)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(.white)
            .padding(3)
        }
        .frame(width: width, height: laneHeight - 6, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).stroke(isSelected ? Color.accentColor : .white.opacity(0.3),
                                                           lineWidth: isSelected ? 2 : 1))
        .overlay(alignment: .trailing) {
            // Drag the right edge to change the scene length.
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .frame(width: 8)
                .overlay(Capsule().fill(.white.opacity(0.8)).frame(width: 3, height: 18))
                .onHover { inside in inside ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
                .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        resizing = (index, max(timed.duration + value.translation.width / pointsPerSecond, 1))
                    }
                    .onEnded { _ in
                        if let resizing { model.setDuration((resizing.duration * 10).rounded() / 10, forScene: index) }
                        resizing = nil
                    })
        }
        .onTapGesture { model.select(index) }
        .help(String(format: "Scene %d · %.1f s", index + 1, duration))
    }

    private func scrubGesture(pointsPerSecond: CGFloat, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                model.stop()
                model.previewTime = min(max(value.location.x / pointsPerSecond, 0), duration)
            }
    }

    private func timeString(_ seconds: Double, short: Bool = false) -> String {
        short ? String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
              : String(format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }
}
