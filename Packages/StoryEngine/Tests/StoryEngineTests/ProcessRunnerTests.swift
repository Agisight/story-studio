import XCTest
@testable import StoryEngine

final class ProcessRunnerTests: XCTestCase {
    /// Quitting the app must not leave a command (Wan) running with its memory.
    func testTerminateAllStopsARunningCommand() async throws {
        let started = Date()
        let job = Task {
            try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], status: { _ in })
        }
        try await Task.sleep(for: .milliseconds(300))
        ProcessRunner.terminateAll(grace: 1)
        do {
            try await job.value
            XCTFail("A stopped command should end with an error")
        } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// Stop on a job kills its command too.
    func testCancelStopsTheCommand() async throws {
        let started = Date()
        let job = Task {
            try await ProcessRunner.run(URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], status: { _ in })
        }
        try await Task.sleep(for: .milliseconds(300))
        job.cancel()
        do {
            try await job.value
            XCTFail("A cancelled command should throw")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }
}
