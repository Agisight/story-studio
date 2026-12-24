import Foundation

/// Sets up mlx-video for the app: finds Python 3.10–3.13 (installs 3.12 with Homebrew if there is none),
/// creates a private virtual environment and installs mlx-video into it.
/// Everything lives in one folder, so removing that folder removes it all.
public struct MLXVideoInstaller: Sendable {
    public enum Step: Int, CaseIterable, Sendable {
        case python, environment, package, check

        public var title: String {
            switch self {
            case .python: "Find Python 3.12"
            case .environment: "Create a private Python environment"
            case .package: "Download and install mlx-video"
            case .check: "Check the installation"
            }
        }
    }

    /// `~/Library/Application Support/StoryStudio/mlx-video`
    public var folder: URL
    public var packageURL = "https://github.com/Blaizzy/mlx-video/archive/refs/heads/main.zip"

    public init(folder: URL = MLXVideoInstaller.defaultFolder) {
        self.folder = folder
    }

    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StoryStudio/mlx-video", isDirectory: true)
    }

    var environment: URL { folder.appendingPathComponent(".venv", isDirectory: true) }
    var bin: URL { environment.appendingPathComponent("bin", isDirectory: true) }
    /// The environment's Python, for installing more models into it.
    public var python: URL { bin.appendingPathComponent("python") }

    /// The LTX-2 command if it is installed here.
    public var installedExecutable: URL? {
        Self.ltxCommand(in: bin)
    }

    static func ltxCommand(in bin: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: bin.path)) ?? []
        let preferred = "mlx_video.ltx_2.generate"
        let name = names.contains(preferred) ? preferred
            : names.sorted().first { $0.hasPrefix("mlx_video") && $0.contains("ltx") && $0.contains("generate") }
        guard let name else { return nil }
        let url = bin.appendingPathComponent(name)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static let pythonCandidates = ["3.12", "3.13", "3.11", "3.10"].flatMap { version in
        ["/opt/homebrew/bin/python\(version)", "/usr/local/bin/python\(version)",
         "/Library/Frameworks/Python.framework/Versions/\(version)/bin/python3"]
    } + ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"]

    static let brewCandidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]

    /// Runs every step; `step` reports which one is running, `log` every output line.
    /// Returns the path of the installed LTX-2 command.
    public func install(step: @escaping @Sendable (Step) -> Void,
                        log: @escaping @Sendable (String) -> Void) async throws -> URL {
        let fm = FileManager.default

        step(.python)
        var python = try await findPython(log: log)
        if python == nil {
            guard let brew = Self.brewCandidates.first(where: fm.isExecutableFile(atPath:)) else {
                throw AnimationError.notConfigured("""
                    Python 3.10–3.13 isn't installed and Homebrew isn't either. \
                    Install Python 3.12 from python.org/downloads, then press Install again.
                    """)
            }
            log("Installing Python 3.12 with Homebrew…")
            try await ProcessRunner.run(URL(fileURLWithPath: brew), arguments: ["install", "python@3.12"], status: log)
            python = try await findPython(log: log)
        }
        guard let python else { throw AnimationError.notConfigured("Python 3.12 was installed but can't be found.") }
        log("Using \(python.path)")

        step(.environment)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if !fm.isExecutableFile(atPath: bin.appendingPathComponent("python").path) {
            try await ProcessRunner.run(python, arguments: ["-m", "venv", environment.path], status: log)
        }
        let pip = bin.appendingPathComponent("python")
        try await ProcessRunner.run(pip, arguments: ["-m", "pip", "install", "--upgrade", "pip"], status: log)

        step(.package)
        try await ProcessRunner.run(pip, arguments: ["-m", "pip", "install", "--upgrade", packageURL], status: log)

        step(.check)
        guard let command = installedExecutable else {
            let names = (try? fm.contentsOfDirectory(atPath: bin.path))?.filter { $0.hasPrefix("mlx") } ?? []
            throw AnimationError.notConfigured("mlx-video installed, but its LTX-2 command wasn't found. Found: \(names.joined(separator: ", "))")
        }
        try await ProcessRunner.run(command, arguments: ["--help"], status: { _ in })
        log("Ready: \(command.path)")
        return command
    }

    private func findPython(log: @escaping @Sendable (String) -> Void) async throws -> URL? {
        for path in Self.pythonCandidates where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path)
            do {
                try await ProcessRunner.run(url, arguments: [
                    "-c", "import sys; sys.exit(0 if (3, 10) <= sys.version_info[:2] <= (3, 13) else 1)",
                ], status: { _ in })
                return url
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log("Skipping \(path): unsupported version")
            }
        }
        return nil
    }
}
