import Foundation

/// Shared file-based bridge between Feedback on iOS and the ProcrastiMate app through the team's
/// `group.com.stefan.shared` App Group container (`procrastimate-feedback/`).
///
/// ProcrastiMate writes `catalog.json` from its local database while signed in and deletes it on
/// sign-out. Feedback reads `catalog.json` offline, stages each post under `staging/<uuid>/`, and
/// atomically moves it into `inbox/<uuid>/` for ProcrastiMate to ingest directly into its local store.
enum ProcrastimateBridge {
    static let appGroup = "group.com.stefan.shared"
    static let directoryName = "procrastimate-feedback"
    static let schemaVersion = 1
    static let fileMaxBytes = 2_000_000_000
    static let inboxChangedNotification = Notification.Name("feedback.procrastimate.inboxChanged")

    static func isLowercaseUUID(_ value: String) -> Bool {
        guard let parsed = UUID(uuidString: value) else { return false }
        return parsed.uuidString.lowercased() == value
    }

    struct Catalog: Codable, Equatable, Sendable {
        let version: Int
        let accountId: String
        let projects: [Project]
    }

    struct Project: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let icon: String?
        let owner: Owner?
        let top: Bool?
        let sections: [Section]

        /// ProcrastiMate's own SF Symbol for each of its icon names (`ProjectIcons.swift` there).
        var systemImage: String {
            switch icon {
            case "home": "house"
            case "work": "briefcase"
            case "errands": "checklist"
            case "shopping": "cart"
            case "groceries": "basket"
            case "money": "banknote"
            case "bills": "receipt"
            case "health": "cross.case"
            case "fitness": "dumbbell"
            case "food": "fork.knife"
            case "travel": "airplane"
            case "car": "car"
            case "learning": "graduationcap"
            case "reading": "book"
            case "ideas": "lightbulb"
            case "writing": "pencil"
            case "code": "chevron.left.forwardslash.chevron.right"
            case "calendar": "calendar"
            case "family": "person.3"
            case "pets": "pawprint"
            case "garden": "leaf"
            case "cleaning": "bubbles.and.sparkles"
            case "repairs": "wrench.and.screwdriver"
            case "documents": "doc.text"
            case "email": "envelope"
            case "calls": "phone"
            case "music": "music.note"
            case "movies": "film"
            case "games": "gamecontroller"
            case "gifts": "gift"
            case "art": "paintbrush"
            case "photos": "camera"
            case "outdoors": "mountain.2"
            case "goals": "target"
            case "favorites": "star"
            case "love": "heart"
            case "someday": "moon"
            default: "number"
            }
        }
    }

    struct Section: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
    }

    struct Owner: Codable, Hashable, Sendable {
        let id: String
        let name: String
    }

    struct Attachment: Codable, Hashable, Sendable {
        let id: String
        var width: Int?
        var height: Int?
        var name: String?
        var type: String?
        var bytes: Int?
    }

    struct Place: Codable, Hashable, Sendable {
        var projectId: String
        var sectionId: String?
        var sectionName: String?
        var space: String?
    }

    struct Destination: Hashable, Sendable {
        let project: Project
        let place: Place

        var section: String? { project.sections.first { $0.id == place.sectionId }?.name ?? place.sectionName }
        var text: String { [project.name, section].compactMap { $0 }.joined(separator: " / ") }

        /// Matches `procrastimateProject` by id, else by name ignoring case (poster's own before
        /// shared ones), and in it `procrastimateSection` by name ignoring case. Own projects can
        /// create a missing section; shared projects land at the project top when `top` is true, or
        /// in the sole editable section when shared by sections.
        static func find(project named: String, section: String?, in projects: [Project]) -> Result<Destination, Failure> {
            let lower = { (text: String) in text.lowercased() }
            let ordered = projects.filter { $0.owner == nil } + projects.filter { $0.owner != nil }
            guard let project = ordered.first(where: { $0.id == named }) ?? ordered.first(where: { lower($0.name) == lower(named) }) else {
                return .failure(.noProject(named))
            }
            let place = Place(projectId: project.id, space: project.owner?.id)
            let name = section?.trimmingCharacters(in: .whitespaces) ?? ""
            if let existing = project.sections.first(where: { !name.isEmpty && lower($0.name) == lower(name) }) {
                return .success(Destination(project: project, place: Place(projectId: project.id, sectionId: existing.id, space: place.space)))
            }
            if !name.isEmpty, project.owner == nil {
                return .success(Destination(project: project, place: Place(projectId: project.id, sectionName: name, space: place.space)))
            }
            if project.top ?? true { return .success(Destination(project: project, place: place)) }
            if project.sections.count == 1 {
                return .success(Destination(project: project, place: Place(projectId: project.id, sectionId: project.sections[0].id, space: place.space)))
            }
            return .failure(.onlySections(project: project.name, sections: project.sections.map(\.name), section: name.isEmpty ? nil : name))
        }
    }

    struct InboxPost: Codable, Equatable, Sendable {
        let version: Int
        let id: String
        let accountId: String
        let title: String
        let naming: TaskTitle?
        let place: Place
        let image: Attachment
        let report: Attachment
        let files: [Attachment]
        /// Epoch milliseconds.
        let createdAt: Int64
    }

    enum Failure: LocalizedError, Equatable {
        case unavailable
        case signedOut
        case imageTooLarge
        case fileTooLarge(String)
        case noProject(String)
        case onlySections(project: String, sections: [String], section: String?)
        case invalidID(String)

        var errorDescription: String? {
            switch self {
            case .unavailable: "ProcrastiMate's shared App Group isn't available in this build."
            case .signedOut: "Open ProcrastiMate and sign in on this device, then try again."
            case .imageTooLarge: "The image could not be made small enough to attach."
            case .fileTooLarge(let name): "\(name) is over the \(ProcrastimateBridge.fileMaxBytes / 1_000_000_000) GB ProcrastiMate keeps as one attachment."
            case .noProject(let name): "ProcrastiMate has no project named \(name) that you can add to. Ask its owner to share it with you, with Can edit."
            case let .onlySections(project, sections, section):
                "You can add to \(project) only in \(sections.joined(separator: ", "))\(section.map { ", not in \($0)" } ?? ""). Ask its owner to share that section with you, with Can edit."
            case .invalidID(let id): "Invalid feedback identifier: \(id)"
            }
        }
    }

    struct Store: Sendable {
        let root: URL

        var catalogURL: URL { root.appending(path: "catalog.json") }
        var stagingURL: URL { root.appending(path: "staging", directoryHint: .isDirectory) }
        var inboxURL: URL { root.appending(path: "inbox", directoryHint: .isDirectory) }

        static func shared() -> Store? {
            guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: ProcrastimateBridge.appGroup) else {
                return nil
            }
            return Store(root: container.appending(path: ProcrastimateBridge.directoryName, directoryHint: .isDirectory))
        }

        func readCatalog() throws -> Catalog {
            let data: Data
            do {
                data = try Data(contentsOf: catalogURL)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                throw Failure.signedOut
            }
            let catalog = try JSONDecoder().decode(Catalog.self, from: data)
            guard catalog.version == ProcrastimateBridge.schemaVersion, !catalog.accountId.isEmpty else {
                throw Failure.signedOut
            }
            return catalog
        }

        /// Stages every byte of the post into `staging/<id>/` and atomically renames it into
        /// `inbox/<id>/`, so ProcrastiMate never observes a partial folder.
        func enqueue(
            _ post: InboxPost,
            full: Data,
            thumb: Data,
            report: Data,
            files: [(attachment: Attachment, data: Data)]
        ) throws {
            for id in [post.id, post.image.id, post.report.id] + files.map(\.attachment.id) {
                guard ProcrastimateBridge.isLowercaseUUID(id) else { throw Failure.invalidID(id) }
            }
            let manager = FileManager.default
            // Prefix the staging directory with epoch seconds so `reapStaging` avoids the FileTimestamp required-reason API.
            let staged = stagingURL.appending(path: "\(Int(Date.now.timeIntervalSince1970))-\(post.id)", directoryHint: .isDirectory)
            let destination = inboxURL.appending(path: post.id, directoryHint: .isDirectory)
            try? manager.removeItem(at: staged)
            do {
                try manager.createDirectory(at: staged, withIntermediateDirectories: true)
                try full.write(to: staged.appending(path: "full.jpg"))
                try thumb.write(to: staged.appending(path: "thumb.jpg"))
                try report.write(to: staged.appending(path: "feedback.json"))
                if !files.isEmpty {
                    let filesDir = staged.appending(path: "files", directoryHint: .isDirectory)
                    try manager.createDirectory(at: filesDir, withIntermediateDirectories: true)
                    for file in files {
                        try file.data.write(to: filesDir.appending(path: file.attachment.id))
                    }
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                try encoder.encode(post).write(to: staged.appending(path: "post.json"), options: .atomic)
                try manager.createDirectory(at: inboxURL, withIntermediateDirectories: true)
                try manager.moveItem(at: staged, to: destination)
            } catch {
                try? manager.removeItem(at: staged)
                throw error
            }
        }

        /// Removes leftover folders in `staging/` from an earlier crashed write. Call on cold launch.
        func reapStaging(olderThan age: TimeInterval = 600, now: Date = .now) {
            let manager = FileManager.default
            guard let items = try? manager.contentsOfDirectory(
                at: stagingURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }
            let cutoff = now.timeIntervalSince1970 - age
            for item in items {
                let name = item.lastPathComponent
                let created = name.split(separator: "-", maxSplits: 1).first.flatMap { TimeInterval($0) }
                if created == nil || created! <= cutoff {
                    try? manager.removeItem(at: item)
                }
            }
        }
    }
}
