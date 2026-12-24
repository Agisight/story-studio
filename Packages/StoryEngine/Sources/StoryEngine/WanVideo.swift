import CoreGraphics
import Foundation

/// Wan2.2 TI2V-5B through mlx-video: picture + prompt → clip. Five billion parameters instead of LTX-2's
/// nineteen, so it runs on a 16 GB Mac. Uses a model converted to MLX by `WanModelInstaller`.
public struct WanVideoAnimator: SceneAnimator {
    /// `mlx_video.wan_2.generate` in the mlx-video environment.
    public var executable: URL
    /// Converted MLX model folder (has `config.json`).
    public var modelFolder: URL
    /// Longest side in pixels, rounded to a multiple of 32.
    public var longSide: Int
    /// Diffusion steps: fewer is faster, 40 is the model's own default.
    public var steps: Int
    /// Longest clip in frames (4n + 1). Memory grows with every frame: 73 (3 s) on a 16 GB Mac.
    public var maxFrames: Int
    /// mlx-video VAE tiling for the last step ("aggressive", "default"…); nil leaves its "auto". "auto" decodes
    /// clips under 512 px in one piece, in float32, which reached 28 GB on a 16 GB Mac.
    public var tiling: String?
    /// A LoRA fine-tune merged into the model at load time (mlx-video `--lora PATH STRENGTH`).
    public var lora: (url: URL, strength: Double)?

    public static let fps = 24

    public init(executable: URL, modelFolder: URL, longSide: Int = 832, steps: Int = 25, maxFrames: Int = 121,
                tiling: String? = nil, lora: (url: URL, strength: Double)? = nil) {
        self.executable = executable
        self.modelFolder = modelFolder
        self.longSide = longSide
        self.steps = steps
        self.maxFrames = maxFrames
        self.tiling = tiling
        self.lora = lora
    }

    public var supportsEndFrame: Bool { false }

    public func animate(_ request: AnimationRequest, status: @escaping @Sendable (String) -> Void) async throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AnimationError.notConfigured("mlx-video isn't installed. Install it in Settings → Animation.")
        }
        guard FileManager.default.fileExists(atPath: modelFolder.appendingPathComponent("config.json").path) else {
            throw AnimationError.notConfigured("The Wan2.2 model isn't set up yet. Install it in Settings → Animation.")
        }
        let (width, height) = Self.size(aspect: request.aspect, longSide: longSide)
        var arguments = [
            "--model-dir", modelFolder.path,
            "--prompt", request.prompt,
            "--image", request.image.path,
            "--width", String(width),
            "--height", String(height),
            "--num-frames", String(Self.frameCount(duration: request.duration, maxFrames: maxFrames)),
            "--steps", String(steps),
            "--output-path", request.output.path,
        ]
        if let tiling { arguments += ["--tiling", tiling] }
        if let lora { arguments += ["--lora", lora.url.path, String(format: "%.2f", lora.strength)] }
        try? FileManager.default.removeItem(at: request.output)
        // Same generator, but its T5 text encoder stays in bfloat16 instead of being upcast to float32:
        // 11 GB instead of 22 GB while the prompt is encoded, which is what pushed a 16 GB Mac into swap.
        let python = executable.deletingLastPathComponent().appendingPathComponent("python")
        if FileManager.default.isExecutableFile(atPath: python.path) {
            try await ProcessRunner.run(python, arguments: ["-c", Self.lightT5Launcher] + arguments, status: status)
        } else {
            try await ProcessRunner.run(executable, arguments: Self.withoutTiling(arguments), status: status)
        }
        guard FileManager.default.fileExists(atPath: request.output.path) else { throw AnimationError.noOutput }
    }

    static func withoutTiling(_ arguments: [String]) -> [String] {
        guard let index = arguments.firstIndex(of: "--tiling") else { return arguments }
        var arguments = arguments
        arguments.removeSubrange(index...min(index + 1, arguments.count - 1))
        return arguments
    }

    /// Runs mlx-video's Wan generator with a bfloat16 T5 loader. The attention inside T5 already computes
    /// in float32 (text_encoder.py), so only the stored weights get smaller. Falls back to the original
    /// loader if mlx-video's T5 changes shape.
    static let lightT5Launcher = """
        import inspect
        import sys
        import mlx.core as mx
        import mlx_video.models.wan_2.utils as utils
        import mlx_video.models.wan_2.generate as generate

        original = utils.load_t5_encoder

        def load_t5_bf16(model_path, config):
            try:
                from mlx_video.models.wan_2.text_encoder import T5Encoder
                encoder = T5Encoder(vocab_size=config.t5_vocab_size, dim=config.t5_dim, dim_attn=config.t5_dim_attn,
                                    dim_ffn=config.t5_dim_ffn, num_heads=config.t5_num_heads,
                                    num_layers=config.t5_num_layers, num_buckets=config.t5_num_buckets, shared_pos=False)
                weights = mx.load(str(model_path))
                encoder.load_weights([(k, v.astype(mx.bfloat16)) for k, v in weights.items()])
                mx.eval(encoder.parameters())
                print("Loading T5 encoder in bfloat16 (11 GB)", flush=True)
                return encoder
            except (TypeError, AttributeError, ValueError) as error:
                print(f"bfloat16 T5 not possible ({error}); using the original loader", flush=True)
                return original(model_path, config)

        utils.load_t5_encoder = load_t5_bf16
        generate.load_t5_encoder = load_t5_bf16
        arguments = sys.argv[1:]
        if "--tiling" in arguments and '"--tiling"' not in inspect.getsource(generate):
            index = arguments.index("--tiling")
            del arguments[index:index + 2]
            print("This mlx-video can't tile the decoder; decoding in one piece", flush=True)
        sys.argv = ["mlx_video.wan_2.generate"] + arguments
        generate.main()
        """

    /// Wan's VAE downsamples by 16 and the transformer patches by 2: sides divisible by 32.
    static func size(aspect: CGFloat, longSide: Int) -> (Int, Int) {
        // 128 is the floor so a 256 px long side keeps its shape (256 × 160 for 16:9).
        func snap(_ value: CGFloat) -> Int { max(128, Int((value / 32).rounded()) * 32) }
        let long = snap(CGFloat(longSide))
        return aspect >= 1 ? (long, snap(CGFloat(long) / aspect)) : (snap(CGFloat(long) * aspect), long)
    }

    /// Wan needs 4n + 1 frames; capped (121 = 5 s by default) to keep memory in check.
    static func frameCount(duration: Double, maxFrames: Int = 121) -> Int {
        min(max(1, Int((duration * Double(fps) / 4).rounded())), max(1, (maxFrames - 1) / 4)) * 4 + 1
    }
}

/// Gets a Wan2.2 model in mlx-video's format. By default it downloads a copy someone already converted
/// to MLX with an 8-bit transformer, straight into place. The other way downloads the original weights,
/// converts them (transformer in 4-bit) and deletes the originals; that needs far more disk on the way.
public struct WanModelInstaller: Sendable {
    public enum Step: Int, CaseIterable, Sendable {
        case libraries, download, convert, cleanup

        public var title: String { title(ready: false) }

        public func title(ready: Bool) -> String {
            switch self {
            case .libraries: ready ? "Add the tokenizer library" : "Add conversion libraries (PyTorch)"
            case .download: ready ? "Download the ready MLX model (8-bit)" : "Download the original model"
            case .convert: "Convert to MLX, 4-bit"
            case .cleanup: "Delete the original download"
            }
        }

        public static func steps(ready: Bool) -> [Step] {
            ready ? [.libraries, .download] : allCases
        }
    }

    /// Which Wan model: both take a picture and a prompt.
    public enum Variant: String, CaseIterable, Sendable {
        /// 5B, single model, fits a 16 GB Mac.
        case ti2v5B
        /// Two 14B models (high and low noise): better motion, needs a lot more memory and disk.
        case i2v14B

        public var repo: String {
            switch self {
            case .ti2v5B: "Wan-AI/Wan2.2-TI2V-5B"
            case .i2v14B: "Wan-AI/Wan2.2-I2V-A14B"
            }
        }

        /// Already in mlx-video's layout (config.json, model/t5_encoder/vae .safetensors), transformer
        /// quantized to 8-bit; made with mlx-video's own converter, per the model cards.
        public var readyRepo: String? {
            switch self {
            case .ti2v5B: "Anes1032/Wan2.2-TI2V-5B-mlx-q8"
            case .i2v14B: "Anes1032/Wan2.2-I2V-A14B-mlx-q8"
            }
        }

        var folderName: String {
            switch self {
            case .ti2v5B: "Wan2.2-TI2V-5B"
            case .i2v14B: "Wan2.2-I2V-A14B"
            }
        }
    }

    /// Files the converter reads; README images and examples are skipped.
    public static let patterns = ["*.safetensors", "*.json", "*.pth"]

    public var variant: Variant
    /// Download the ready MLX copy instead of converting the original.
    public var useReady: Bool
    /// `~/Library/Application Support/StoryStudio/models`
    public var root: URL
    /// The mlx-video environment's Python.
    public var python: URL

    public init(variant: Variant = .ti2v5B, useReady: Bool = true, root: URL = WanModelInstaller.defaultRoot, python: URL) {
        self.variant = variant
        self.useReady = useReady && variant.readyRepo != nil
        self.root = root
        self.python = python
    }

    /// What gets downloaded.
    public var repo: String { useReady ? variant.readyRepo ?? variant.repo : variant.repo }
    public var steps: [Step] { Step.steps(ready: useReady) }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StoryStudio/models", isDirectory: true)
    }

    public var modelFolder: URL { root.appendingPathComponent("\(variant.folderName)-MLX", isDirectory: true) }
    public var downloadFolder: URL { root.appendingPathComponent("\(variant.folderName)-original", isDirectory: true) }
    /// Config, text encoder and a transformer are all in place (a download stopped halfway isn't "installed").
    public var isInstalled: Bool {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: modelFolder.appendingPathComponent(name).path) }
        return has("config.json") && has("t5_encoder.safetensors")
            && (has("model.safetensors") || has("low_noise_model.safetensors"))
    }

    public func install(step: @escaping @Sendable (Step) -> Void,
                        log: @escaping @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        if useReady { return try await installReady(step: step, log: log) }

        step(.libraries)
        try await ProcessRunner.run(python, arguments: [
            "-m", "pip", "install", "--upgrade", "torch", "huggingface_hub", "transformers", "sentencepiece",
        ], status: log)

        step(.download)
        let patterns = Self.patterns.map { "'\($0)'" }.joined(separator: ", ")
        try await ProcessRunner.run(python, arguments: [
            "-c",
            """
            from huggingface_hub import snapshot_download
            snapshot_download(repo_id='\(repo)', local_dir=r'''\(downloadFolder.path)''', allow_patterns=[\(patterns)])
            print('Download finished')
            """,
        ], status: log)

        step(.convert)
        try? fm.removeItem(at: modelFolder)
        try await ProcessRunner.run(python, arguments: [
            "-m", "mlx_video.models.wan_2.convert",
            "--checkpoint-dir", downloadFolder.path,
            "--output-dir", modelFolder.path,
            "--quantize", "--bits", "4",
        ], status: log)
        guard isInstalled else { throw AnimationError.notConfigured("Conversion finished, but the model files are missing.") }

        step(.cleanup)
        try? fm.removeItem(at: downloadFolder)
        log("Ready: \(modelFolder.path)")
        return modelFolder
    }

    /// Ready copy: no PyTorch, no conversion, nothing to clean up. A stopped download resumes next time.
    private func installReady(step: @escaping @Sendable (Step) -> Void,
                              log: @escaping @Sendable (String) -> Void) async throws -> URL {
        step(.libraries)
        try await ProcessRunner.run(python, arguments: [
            "-m", "pip", "install", "--upgrade", "huggingface_hub", "sentencepiece",
        ], status: log)

        step(.download)
        try await ProcessRunner.run(python, arguments: [
            "-c",
            """
            from huggingface_hub import snapshot_download
            snapshot_download(repo_id='\(repo)', local_dir=r'''\(modelFolder.path)''', allow_patterns=['*.safetensors', '*.json'])
            print('Download finished')
            """,
        ], status: log)
        guard isInstalled else { throw AnimationError.notConfigured("The download finished, but the model files are missing.") }
        log("Ready: \(modelFolder.path)")
        return modelFolder
    }
}
