import StoryEngine
import SwiftUI

/// One way to bring a picture to life, with what it costs this Mac.
struct VideoModelOption: Identifiable {
    enum ID: String, CaseIterable {
        case wan5B, wan14B, ltxDistilled, ltxFull, grok, veo
    }

    let id: ID
    let title: String
    let summary: String
    /// Hugging Face repo whose size is looked up live; `nil` for the cloud.
    let repo: String?
    let probeSuffixes: [String]
    /// Rough peak memory while generating, in GB. An estimate from the model's size, not a measurement.
    let memoryGB: Double
    /// 1…5, compared with each other.
    let quality: Int
    let speed: String
    let endFrame: Bool
    let note: String?

    static let all: [VideoModelOption] = [
        VideoModelOption(id: .wan5B, title: "Wan2.2 TI2V 5B", summary: "Light model, downloaded ready for MLX with an 8-bit transformer.",
                         repo: WanModelInstaller.Variant.ti2v5B.readyRepo, probeSuffixes: [".safetensors", ".json"],
                         memoryGB: 12, quality: 3, speed: "Minutes per clip", endFrame: false,
                         note: "No conversion on this Mac: the download is what stays on disk. 11 GB of it is the text encoder."),
        VideoModelOption(id: .wan14B, title: "Wan2.2 I2V 14B", summary: "Two 14B models, 8-bit: smoother, more natural motion.",
                         repo: WanModelInstaller.Variant.i2v14B.readyRepo, probeSuffixes: [".safetensors", ".json"],
                         memoryGB: 40, quality: 4, speed: "Slow", endFrame: false, note: nil),
        VideoModelOption(id: .ltxDistilled, title: "LTX-2 distilled (MLX)", summary: "19B, already converted for Mac, fewer steps.",
                         repo: "prince-canuma/LTX-2-distilled", probeSuffixes: [".safetensors", ".json"],
                         memoryGB: 48, quality: 4, speed: "Medium", endFrame: true,
                         note: "Also downloads a text encoder on first run."),
        VideoModelOption(id: .ltxFull, title: "LTX-2 full repo", summary: "Every LTX-2 checkpoint at once (mlx-video's default).",
                         repo: "Lightricks/LTX-2", probeSuffixes: [".safetensors", ".json"],
                         memoryGB: 48, quality: 4, speed: "Medium", endFrame: true, note: nil),
        VideoModelOption(id: .grok, title: "Grok Imagine (cloud)", summary: "xAI's servers do the work; the picture is uploaded.",
                         repo: nil, probeSuffixes: [], memoryGB: 0, quality: 5, speed: "Fast", endFrame: false,
                         note: "Paid per clip; needs an xAI API key with credits (not a SuperGrok subscription)."),
        VideoModelOption(id: .veo, title: "Veo 3.1 (Google cloud)", summary: "Google's servers do the work; start and end frame, with sound.",
                         repo: nil, probeSuffixes: [], memoryGB: 0, quality: 5, speed: "Fast", endFrame: true,
                         note: "From about $0.05 per second (Lite); needs a Gemini API key with billing."),
    ]

    static func title(of variant: WanModelInstaller.Variant) -> String {
        switch variant {
        case .ti2v5B: "Wan2.2 TI2V 5B"
        case .i2v14B: "Wan2.2 I2V 14B"
        }
    }
}

/// Settings → Animation: every model side by side, with download size, memory and quality.
struct ModelCatalogView: View {
    @Environment(StudioModel.self) private var model
    @State private var sizes: [VideoModelOption.ID: ModelSizeProbe.Info] = [:]
    @State private var failed: Set<VideoModelOption.ID> = []
    let onInstallWan: (WanModelInstaller.Variant) -> Void

    private let memory = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
    private var freeDisk: Int64? {
        (try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            builtIn
            ForEach(VideoModelOption.all) { option in
                card(option)
            }
            Text("Download sizes come live from Hugging Face. Memory is an estimate from each model's size. This Mac: \(Int(memory.rounded())) GB memory\(freeDisk.map { ", \(ModelsView.bytes($0)) free on disk" } ?? "").")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task { await loadSizes() }
    }

    private var builtIn: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "figure.walk.motion").font(.title3).foregroundStyle(.green).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text("Living picture (native Apple, built in)").font(.headline)
                Text("Vision cuts out the subject, Core Image moves it in front of the background. 0 GB, instant, keeps text sharp. Turn it on per scene.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(.green.opacity(0.08)))
    }

    private func card(_ option: VideoModelOption) -> some View {
        let selected = isSelected(option)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? Color.accentColor : .secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(option.title).font(.headline)
                    Spacer()
                    stars(option.quality)
                }
                Text(option.summary).font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    chip(downloadText(option), systemImage: "arrow.down.circle", color: diskColor(option))
                    if option.memoryGB > 0 {
                        chip("~\(Int(option.memoryGB)) GB RAM", systemImage: "memorychip",
                             color: option.memoryGB <= memory * 0.85 ? .green : .red)
                    }
                    chip(option.speed, systemImage: "timer", color: .secondary)
                    if option.endFrame { chip("End frame", systemImage: "arrow.right.to.line", color: .secondary) }
                }
                if let note = option.note { Text(note).font(.caption2).foregroundStyle(.secondary) }
                if option.memoryGB > memory * 0.85 {
                    Text("Too big for this Mac's \(Int(memory.rounded())) GB of memory: it will most likely fail or swap heavily.")
                        .font(.caption2).foregroundStyle(.red)
                }
                if selected, let variant = wanVariant(option), !isWanInstalled(variant) {
                    Button("Install…") { onInstallWan(variant) }
                        .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { select(option) }
    }

    private func stars(_ count: Int) -> some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { index in
                Image(systemName: index <= count ? "star.fill" : "star")
                    .font(.caption2)
                    .foregroundStyle(index <= count ? Color.yellow : Color.secondary.opacity(0.4))
            }
        }
        .help("Quality compared with the other models")
    }

    private func chip(_ text: String, systemImage: String, color: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
            .foregroundStyle(color)
    }

    private func downloadText(_ option: VideoModelOption) -> String {
        guard option.repo != nil else { return "No download" }
        if let size = sizes[option.id] { return ModelsView.bytes(size.bytes) }
        return failed.contains(option.id) ? "Size unknown" : "Checking…"
    }

    private func diskColor(_ option: VideoModelOption) -> Color {
        guard let size = sizes[option.id], let free = freeDisk else { return .secondary }
        return size.bytes < free ? .green : .red
    }

    private func wanVariant(_ option: VideoModelOption) -> WanModelInstaller.Variant? {
        switch option.id {
        case .wan5B: .ti2v5B
        case .wan14B: .i2v14B
        default: nil
        }
    }

    private func isWanInstalled(_ variant: WanModelInstaller.Variant) -> Bool {
        WanModelInstaller(variant: variant, python: URL(fileURLWithPath: "/")).isInstalled
    }

    private func isSelected(_ option: VideoModelOption) -> Bool {
        let animation = model.animation
        switch option.id {
        case .wan5B: return animation.kind == .wan && animation.wanVariant == .ti2v5B
        case .wan14B: return animation.kind == .wan && animation.wanVariant == .i2v14B
        case .ltxDistilled: return animation.kind == .mlxVideo && animation.effectiveModelRepo == option.repo
        case .ltxFull: return animation.kind == .mlxVideo && animation.effectiveModelRepo == option.repo
        case .grok: return animation.kind == .grok
        case .veo: return animation.kind == .gemini
        }
    }

    private func select(_ option: VideoModelOption) {
        let animation = model.animation
        switch option.id {
        case .wan5B, .wan14B:
            animation.kind = .wan
            if let variant = wanVariant(option) { animation.wanVariant = variant }
        case .ltxDistilled, .ltxFull:
            animation.kind = .mlxVideo
            animation.modelRepo = option.repo ?? ""
        case .grok:
            animation.kind = .grok
        case .veo:
            animation.kind = .gemini
        }
    }

    private func loadSizes() async {
        await withTaskGroup(of: (VideoModelOption.ID, ModelSizeProbe.Info?).self) { group in
            for option in VideoModelOption.all {
                guard let repo = option.repo, sizes[option.id] == nil else { continue }
                let suffixes = option.probeSuffixes
                group.addTask { (option.id, try? await ModelSizeProbe.size(of: repo, suffixes: suffixes)) }
            }
            for await (id, info) in group {
                if let info { sizes[id] = info } else { failed.insert(id) }
            }
        }
    }
}
