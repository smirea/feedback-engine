import Foundation
import UniformTypeIdentifiers

/// A file the app adds to every export but the image, made when a capture is taken.
public struct FeedbackFile {
    /// The file's name in every export, such as `store.json`.
    public var name: String
    /// The media type. Without it, the name's extension picks one, such as `application/json` for
    /// `.json`, or `application/octet-stream` for an extension the system does not know.
    public var type: String?
    /// Makes the file when a capture is taken, so it matches the screenshot. `nil` leaves the file
    /// out, for a screen that has nothing to put in it. It runs on the main actor so it can read the
    /// app's state as it is, and should encode a large state in a task of its own.
    public var data: @MainActor () async throws -> Data?

    public init(name: String, type: String? = nil, data: @escaping @MainActor () async throws -> Data?) {
        self.name = name
        self.type = type
        self.data = data
    }
}

/// A file the app's function made, ready for every export.
struct AppFile: Sendable, Equatable {
    let name: String
    let type: String
    let data: Data
}

/// A file the app registered that could not be made, and why.
struct FileFailure: Sendable {
    let name: String
    let error: any Error
}

enum AppFiles {
    /// How long the editor waits for a file before it opens without it.
    static let seconds = 10

    /// Names the package's own files take in an export.
    private static let reserved: Set<String> = ["feedback.json", "feedback.png", "feedback.jpg"]

    enum Invalid: LocalizedError, Equatable {
        case name(String)
        case reserved(String)
        case repeated(String)
        case late

        var errorDescription: String? {
            switch self {
            case .name(let name): "A feedback file needs a plain file name, not \"\(name)\"."
            case .reserved(let name): "\(name) is Feedback's own file. Give the app's file another name."
            case .repeated(let name): "Two feedback files are named \(name)."
            case .late: "It took longer than \(AppFiles.seconds) seconds."
            }
        }
    }

    /// Throws on a name that would collide in a ZIP, so a bad list fails where the app sets it.
    static func check(_ files: [FeedbackFile]) throws {
        var seen: Set<String> = []
        for file in files {
            if file.name.isEmpty || file.name.contains("/") { throw Invalid.name(file.name) }
            if reserved.contains(file.name) { throw Invalid.reserved(file.name) }
            if !seen.insert(file.name).inserted { throw Invalid.repeated(file.name) }
        }
    }

    static func type(of name: String) -> String {
        let ext = (name as NSString).pathExtension
        return ext.isEmpty ? "application/octet-stream" : UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    /// Starts every function at once, so each file is the app's state at the moment of the capture.
    /// One that throws or takes longer than `timeout` leaves its file out and is reported, so one
    /// broken file never blocks feedback. A late function is cancelled and never awaited.
    @MainActor
    static func make(_ files: [FeedbackFile], timeout: Duration = .seconds(seconds)) async -> (files: [AppFile], failures: [FileFailure]) {
        let tasks = files.map { file in Task { @MainActor in try await race(file, timeout: timeout) } }
        var made: [AppFile] = []
        var failures: [FileFailure] = []
        for (file, task) in zip(files, tasks) {
            do {
                if let data = try await task.value { made.append(AppFile(name: file.name, type: file.type ?? type(of: file.name), data: data)) }
            } catch {
                failures.append(FileFailure(name: file.name, error: error))
            }
        }
        return (made, failures)
    }

    /// The function's result, or `Invalid.late` once `timeout` passes, whichever comes first. A
    /// function that holds the main actor past the timeout finishes before the timer can fire, so its
    /// result is checked against the clock too.
    @MainActor
    private static func race(_ file: FeedbackFile, timeout: Duration) async throws -> Data? {
        let start = ContinuousClock.now
        let gate = Gate()
        return try await withCheckedThrowingContinuation { continuation in
            gate.continuation = continuation
            let work = Task { @MainActor in
                do {
                    let data = try await file.data()
                    if ContinuousClock.now - start > timeout { gate.finish(.failure(Invalid.late)) } else { gate.finish(.success(data)) }
                } catch {
                    gate.finish(.failure(error))
                }
            }
            gate.timer = Task { @MainActor in
                guard (try? await Task.sleep(for: timeout)) != nil else { return }
                work.cancel()
                gate.finish(.failure(Invalid.late))
            }
        }
    }

    /// Resumes the continuation once: the function's answer or the timer, whichever is first.
    @MainActor
    private final class Gate {
        var continuation: CheckedContinuation<Data?, any Error>?
        var timer: Task<Void, Never>?

        func finish(_ result: Result<Data?, any Error>) {
            continuation?.resume(with: result)
            continuation = nil
            timer?.cancel()
        }
    }
}
