import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image-to-video: bring one scene picture to life from a prompt, optionally ending on a given frame.
public struct AnimationRequest: Sendable {
    public var image: URL
    public var endImage: URL?
    public var prompt: String
    public var duration: Double
    /// Width / height of the source picture.
    public var aspect: CGFloat
    public var output: URL

    public init(image: URL, endImage: URL?, prompt: String, duration: Double, aspect: CGFloat, output: URL) {
        self.image = image
        self.endImage = endImage
        self.prompt = prompt
        self.duration = duration
        self.aspect = aspect
        self.output = output
    }
}

public protocol SceneAnimator: Sendable {
    var supportsEndFrame: Bool { get }
    /// Writes an MP4 to `request.output`. `status` receives short human-readable progress lines.
    func animate(_ request: AnimationRequest, status: @escaping @Sendable (String) -> Void) async throws
}

public enum AnimationError: LocalizedError {
    case notConfigured(String)
    case processFailed(Int32, String)
    case server(String)
    case noOutput

    public var errorDescription: String? {
        switch self {
        case .notConfigured(let message): message
        case .processFailed(let status, let log): "Generator exited with code \(status).\n\(log)"
        case .server(let message): message
        case .noOutput: "The generator finished but no video was written."
        }
    }
}

// MARK: - Local: mlx-video (LTX-2 on Apple silicon)

/// Runs `mlx_video.ltx_2.generate` from https://github.com/Blaizzy/mlx-video on this Mac.
/// Supports a start frame (`--image`) and an end frame (`--end-image`).
public struct MLXVideoAnimator: SceneAnimator {
    /// Full path to the `mlx_video.ltx_2.generate` script, e.g. `~/story-studio/.venv/bin/mlx_video.ltx_2.generate`.
    public var executable: URL
    /// Hugging Face repo with the weights; empty uses the tool's default.
    public var modelRepo: String
    /// Longest side of the generated clip in pixels (rounded to a multiple of 64).
    public var longSide: Int
    public var fps: Int
    /// Anything else to pass through, e.g. `--pipeline dev`.
    public var extraArguments: [String]

    public init(executable: URL, modelRepo: String = "", longSide: Int = 768, fps: Int = 24, extraArguments: [String] = []) {
        self.executable = executable
        self.modelRepo = modelRepo
        self.longSide = longSide
        self.fps = fps
        self.extraArguments = extraArguments
    }

    public var supportsEndFrame: Bool { true }

    public func animate(_ request: AnimationRequest, status: @escaping @Sendable (String) -> Void) async throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AnimationError.notConfigured("mlx-video not found at \(executable.path). Set the path in Settings.")
        }
        let (width, height) = Self.size(aspect: request.aspect, longSide: longSide)
        var arguments = [
            "--prompt", request.prompt,
            "--image", request.image.path,
            "--num-frames", String(Self.frameCount(duration: request.duration, fps: fps)),
            "--width", String(width),
            "--height", String(height),
            "--fps", String(fps),
            "--output-path", request.output.path,
        ]
        if let end = request.endImage { arguments += ["--end-image", end.path] }
        if !modelRepo.isEmpty { arguments += ["--model-repo", modelRepo] }
        arguments += extraArguments

        try? FileManager.default.removeItem(at: request.output)
        try await ProcessRunner.run(executable, arguments: arguments, status: status)
        guard FileManager.default.fileExists(atPath: request.output.path) else { throw AnimationError.noOutput }
    }

    /// LTX needs sides divisible by 64.
    static func size(aspect: CGFloat, longSide: Int) -> (Int, Int) {
        func snap(_ value: CGFloat) -> Int { max(256, Int((value / 64).rounded()) * 64) }
        let long = snap(CGFloat(longSide))
        return aspect >= 1 ? (long, snap(CGFloat(long) / aspect)) : (snap(CGFloat(long) * aspect), long)
    }

    /// LTX needs 8k + 1 frames.
    static func frameCount(duration: Double, fps: Int) -> Int {
        max(1, Int((duration * Double(fps) / 8).rounded())) * 8 + 1
    }
}

// MARK: - Cloud: Grok Imagine (xAI)

/// xAI video generation API (https://docs.x.ai/docs/guides/video-generations).
/// Start frame only: the API has no end-frame parameter.
public struct GrokVideoAnimator: SceneAnimator {
    public var apiKey: String
    public var model: String

    public init(apiKey: String, model: String = "grok-imagine-video-1.5") {
        self.apiKey = apiKey
        self.model = model
    }

    public var supportsEndFrame: Bool { false }

    public func animate(_ request: AnimationRequest, status: @escaping @Sendable (String) -> Void) async throws {
        guard !apiKey.isEmpty else { throw AnimationError.notConfigured("Add an xAI API key in Settings.") }
        let base = URL(string: "https://api.x.ai/v1/videos")!

        status("Uploading picture…")
        let body: [String: Any] = [
            "model": model,
            "prompt": request.prompt,
            "image": ["url": try Self.dataURI(for: request.image)],
            "duration": min(max(Int(request.duration.rounded()), 1), 15),
        ]
        var post = URLRequest(url: base.appendingPathComponent("generations"))
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        let created = try await json(for: post)
        guard let requestID = created["request_id"] as? String else {
            throw AnimationError.server("Unexpected answer: \(created)")
        }

        let started = Date()
        while true {
            try await Task.sleep(nanoseconds: 5_000_000_000)
            var poll = URLRequest(url: base.appendingPathComponent(requestID))
            poll.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let result = try await json(for: poll)
            let state = result["status"] as? String ?? "pending"
            switch state {
            case "done":
                guard let video = result["video"] as? [String: Any], let link = video["url"] as? String,
                      let url = URL(string: link) else { throw AnimationError.server("No video URL in \(result)") }
                status("Saving the clip…")
                let (file, _) = try await URLSession.shared.download(from: url)
                try? FileManager.default.removeItem(at: request.output)
                try FileManager.default.moveItem(at: file, to: request.output)
                return
            case "failed", "expired":
                throw AnimationError.server("Generation \(state): \(result)")
            default:
                status("Generating in the cloud… \(Int(Date().timeIntervalSince(started))) s")
            }
        }
    }

    private func json(for request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw AnimationError.server(Self.explain(code: code, body: String(decoding: data, as: UTF8.self)))
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Turns xAI's error answers into what to do next.
    static func explain(code: Int, body: String) -> String {
        let lower = body.lowercased()
        if lower.contains("credits") || lower.contains("license") {
            return """
                The key works, but its xAI team has no API credits. On xAI every API key belongs to a "team" \
                (your API account at console.x.ai), and API use is paid separately from a SuperGrok or X Premium subscription. \
                Open console.x.ai → Billing, add credits or a card, then press Generate again.

                xAI answered \(code): \(body)
                """
        }
        if code == 401 || lower.contains("incorrect api key") || lower.contains("invalid api key") {
            return "xAI doesn't accept this key. Create a new one at console.x.ai → API Keys and paste it again.\n\n\(body)"
        }
        if code == 403 {
            return "xAI refused the request. Check that the key's team has credits and that the key may use the \"video\" endpoints (console.x.ai → API Keys → edit the key's permissions).\n\nxAI answered \(code): \(body)"
        }
        if code == 404 { return "xAI doesn't know the model name in Settings → Animation.\n\n\(body)" }
        return "xAI answered \(code): \(body)"
    }

    /// JPEG, longest side 1280, as a data URI.
    static func dataURI(for url: URL) throws -> String {
        let image = try ImageLoader.load(url, maxPixelSize: 1280)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw StoryError.unreadableImage(url)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw StoryError.unreadableImage(url) }
        return "data:image/jpeg;base64," + (data as Data).base64EncodedString()
    }
}

// MARK: - Process

public enum ProcessRunner {
    /// Commands running right now (Wan, image models, installers), so quitting the app can stop them:
    /// a child process outlives the app otherwise and keeps its memory (about 11 GB for Wan).
    private static let running = RunningProcesses()

    /// Stops every command this app started: asks politely, then kills what is still running after `grace` seconds.
    /// Blocks for at most `grace` seconds; meant for the moment the app quits.
    public static func terminateAll(grace: TimeInterval = 2) {
        let processes = running.all
        guard !processes.isEmpty else { return }
        processes.forEach { if $0.isRunning { $0.terminate() } }
        let deadline = Date().addingTimeInterval(grace)
        while processes.contains(where: \.isRunning), Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        processes.forEach { if $0.isRunning { kill($0.processIdentifier, SIGKILL) } }
    }

    /// Runs a command, streams its last output line to `status`, and kills it when the task is cancelled.
    static func run(_ executable: URL, arguments: [String], status: @escaping @Sendable (String) -> Void) async throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        // Apps started from Finder get a minimal PATH; Homebrew tools (ffmpeg, git) live here.
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        environment["PYTHONUNBUFFERED"] = "1"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let log = LogTail()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            if let line = log.append(String(decoding: data, as: UTF8.self)) { status(line) }
        }

        do {
            try await wait(for: process, pipe: pipe, log: log)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private static func wait(for process: Process, pipe: Pipe, log: LogTail) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                process.terminationHandler = { finished in
                    running.remove(finished)
                    pipe.fileHandleForReading.readabilityHandler = nil
                    if finished.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: AnimationError.processFailed(finished.terminationStatus, log.text))
                    }
                }
                running.insert(process)
                do {
                    try process.run()
                } catch {
                    running.remove(process)
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            guard process.isRunning else { return }
            process.terminate()
            // Python busy on the GPU can sit on SIGTERM; it must not keep its memory after a Stop.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

private final class RunningProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    var all: [Process] {
        lock.lock()
        defer { lock.unlock() }
        return Array(processes.values)
    }

    func insert(_ process: Process) {
        lock.lock()
        processes[ObjectIdentifier(process)] = process
        lock.unlock()
    }

    func remove(_ process: Process) {
        lock.lock()
        processes[ObjectIdentifier(process)] = nil
        lock.unlock()
    }
}

/// Keeps the last lines of a process output; progress bars rewrite their line with `\r`.
final class LogTail: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return lines.suffix(12).joined(separator: "\n")
    }

    /// Returns the newest non-empty line.
    func append(_ chunk: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let parts = chunk.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        lines += parts
        if lines.count > 200 { lines.removeFirst(lines.count - 200) }
        return parts.last
    }
}
