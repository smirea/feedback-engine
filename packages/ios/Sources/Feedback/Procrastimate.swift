#if canImport(UIKit)
import ImageIO
import Security
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Posts feedback to ProcrastiMate as one task: the image export as a task image, the JSON export as a
/// `feedback.json` attachment, and each of the app's own files as an attachment of its own. Uses ProcrastiMate's agent API (`POST /api/tasks`, `PATCH /api/tasks`) and image upload
/// (`PUT /api/images`).
enum Procrastimate {
    /// ProcrastiMate keeps its session here while it is signed in, for the team's other apps.
    static let accessGroup = "FNYFHG5SV7.com.stefan.shared"

    /// The app's `procrastimateProject`, when it names one.
    @MainActor static var project: String? {
        Feedback.procrastimateProject.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the app's entitlements let it read that keychain group. The Share menu lists ProcrastiMate only then,
    /// so an app outside the team never shows an entry that cannot work. A signed-out ProcrastiMate still counts:
    /// the sheet says to sign in.
    static var isAvailable: Bool { Client.session().status != errSecMissingEntitlement }
    /// ProcrastiMate's `FILE_PART_BYTES` and `FILE_MAX_BYTES` (`shared/images.ts`): a file up to the
    /// first goes up in one request, and a longer one in parts of that length.
    static let filePartBytes = 16 * 1024 * 1024
    static let fileMaxBytes = 2_000_000_000

    struct Project: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let icon: String?
        /// Who shared the project, or nil for the poster's own.
        let owner: Owner?
        /// Whether a task may land in no section. False for a project shared by its sections, which
        /// takes one only in them. Nil from a server before it said, which listed no such project.
        let top: Bool?
        /// The sections a task may land in, in the project's order.
        let sections: [Section]

        /// ProcrastiMate's own SF Symbol for each of its icon names (`ProjectIcons.swift` there). A
        /// project without an icon, or with one newer than this list, shows the `#` it always had.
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

    /// An image is `{id, width, height}` and a file `{id, name, type, bytes}`; the server tells them apart by shape.
    struct Attachment: Codable, Hashable, Sendable {
        let id: String
        var width: Int?
        var height: Int?
        var name: String?
        var type: String?
        var bytes: Int?
    }

    /// Where a task goes: the project's top when `sectionId` is nil. `sectionName` is a section the
    /// app names that the project lacks yet: the post creates it. `space` is the owner's id for a
    /// project shared with the poster, whose task lands in the owner's space.
    struct Place: Codable, Hashable, Sendable {
        /// Optional only so a post queued by a version that could post to the Inbox still decodes.
        var projectId: String?
        var sectionId: String?
        var sectionName: String?
        var space: String?
    }

    /// The app's project and section, matched in the projects the poster may add to.
    struct Destination: Hashable, Sendable {
        let project: Project
        let place: Place
        /// The section's name, existing or about to be created.
        var section: String? { project.sections.first { $0.id == place.sectionId }?.name ?? place.sectionName }
        /// `Feedback / ProcrastiMate`, for the sheet, the toast, and the outbox.
        var text: String { [project.name, section].compactMap { $0 }.joined(separator: " / ") }

        /// The app's `procrastimateProject` by id, else by name ignoring case, the poster's own before
        /// shared ones, and in it `procrastimateSection` by name ignoring case, as ProcrastiMate's web
        /// popup finds it. The post creates a missing section in the poster's own project. A guest
        /// cannot add sections, so a shared project without it takes the post at its top, or in its
        /// only section when shared by its sections. Nil with the reason when the poster cannot post.
        static func find(project named: String, section: String?, in projects: [Project]) -> Result<Destination, Procrastimate.Failure> {
            let lower = { (text: String) in text.lowercased() }
            guard let project = projects.first(where: { $0.id == named }) ?? projects.first(where: { lower($0.name) == lower(named) }) else {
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

    /// The projects from the last time the sheet loaded them, so it can post offline.
    static var cachedProjects: [Project] {
        get { UserDefaults.standard.data(forKey: "feedback.procrastimate.projects.v3").flatMap { try? JSONDecoder().decode([Project].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "feedback.procrastimate.projects.v3") }
    }

    enum Failure: LocalizedError {
        case signedOut
        case server(status: Int, message: String?)
        case unreadable
        case imageTooLarge
        case fileTooLarge(String)
        case noProject(String)
        case onlySections(project: String, sections: [String], section: String?)

        var errorDescription: String? {
            switch self {
            case .signedOut: "ProcrastiMate isn't signed in on this device. Open it, sign in, then try again."
            case .server(let status, let message): message.map { "ProcrastiMate: \($0)" } ?? "ProcrastiMate answered \(status)."
            case .unreadable: "ProcrastiMate sent a response Feedback could not read."
            case .imageTooLarge: "The image could not be made small enough to upload."
            case .fileTooLarge(let name): "\(name) is over the \(Procrastimate.fileMaxBytes / 1_000_000_000) GB ProcrastiMate keeps as one attachment."
            case .noProject(let name): "ProcrastiMate has no project named \(name) that you can add to. Ask its owner to share it with you, with Can edit."
            case let .onlySections(project, sections, section):
                "You can add to \(project) only in \(sections.joined(separator: ", "))\(section.map { ", not in \($0)" } ?? ""). Ask its owner to share that section with you, with Can edit."
            }
        }
    }

    struct Client: Sendable {
        let apiURL: URL
        let token: String

        /// Reads the session ProcrastiMate shares through the team's keychain group, as
        /// Notouroboros does. A simulator honors the group only in a signed build, even ad hoc.
        /// An app outside the group never gets here: its Share menu has no ProcrastiMate entry.
        init() throws {
            struct Item: Decodable { let apiURL: String; let token: String }
            let (status, data) = Client.session()
            guard status == errSecSuccess, let data,
                  let item = try? JSONDecoder().decode(Item.self, from: data), !item.token.isEmpty,
                  let apiURL = URL(string: item.apiURL)
            else { throw Failure.signedOut }
            (self.apiURL, self.token) = (apiURL, item.token)
        }

        static func session() -> (status: OSStatus, data: Data?) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "procrastimate-link",
                kSecAttrAccount as String: "default",
                kSecAttrAccessGroup as String: Procrastimate.accessGroup,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? Data)
        }

        /// The poster's own projects in their order, then the ones shared with them to edit, each
        /// with its sections.
        func projects() async throws -> [Project] {
            struct Answer: Decodable { let projects: [Project] }
            let answer: Answer = try decode(await send("GET", "api/feedback/projects"))
            return answer.projects
        }

        /// Stores one image size, or a file under the name and type it is served with. ProcrastiMate
        /// keeps the first bytes stored under an id, so sending them again is safe.
        func put(space: String?, id: String, key: String, data: Data, type: String, file: (name: String, type: String)? = nil) async throws {
            var query = ["id": id, "size": key]
            if let space { query["space"] = space }
            if let file {
                query["name"] = file.name
                query["type"] = file.type
            }
            _ = try await send("PUT", "api/images", query: query, body: data, type: type)
        }

        /// Stores a file whole, or past `filePartBytes` as a multipart upload, as ProcrastiMate's own
        /// clients do. A retry begins the upload again: the server answers `upload: null` once the
        /// file is stored, and drops a second completion of the same id.
        func putFile(space: String?, id: String, data: Data, name: String, type: String) async throws {
            guard data.count > Procrastimate.filePartBytes else {
                return try await put(space: space, id: id, key: "file", data: data, type: "application/octet-stream", file: (name, type))
            }
            struct Begun: Decodable { let upload: String? }
            struct Part: Decodable { let etag: String }
            struct Completion: Encodable { let parts: [String] }
            var query = ["id": id, "size": "file", "name": name, "type": type]
            if let space { query["space"] = space }
            let begun: Begun = try decode(await send("POST", "api/images", query: query))
            guard let upload = begun.upload else { return }
            var etags: [String] = []
            for (index, start) in stride(from: 0, to: data.count, by: Procrastimate.filePartBytes).enumerated() {
                let bytes = data.subdata(in: start..<min(start + Procrastimate.filePartBytes, data.count))
                let part: Part = try decode(await send("PUT", "api/images", query: query.merging(["upload": upload, "part": "\(index + 1)"]) { $1 }, body: bytes, type: "application/octet-stream"))
                etags.append(part.etag)
            }
            _ = try await send("POST", "api/images", query: query.merging(["upload": upload]) { $1 }, json: Completion(parts: etags))
        }

        /// Creates the task with its attachments in one write. The id is the client's, so a retry
        /// whose first answer was lost returns that task instead of adding a second one. With a
        /// `suggestion`, the server renames the task from it after answering, if the name is unchanged.
        func create(id: String, title: String, suggestion: TaskTitle?, place: Place, attachments: [Attachment]) async throws {
            struct NewTask: Encodable { let id: String; let title: String; let titleSuggestion: TaskTitle?; let projectId: String?; let sectionId: String?; let attachments: [Attachment] }
            struct NewSection: Encodable { let projectId: String; let name: String }
            struct Task: Decodable { let id: String }
            struct Created: Decodable { let id: String }
            var sectionId = place.sectionId
            // Adding a section the project already has returns that one, so a retried post adds no second.
            let space = place.space.map { ["space": $0] } ?? [:]
            if sectionId == nil, let projectId = place.projectId, let name = place.sectionName {
                let section: Created = try decode(await send("POST", "api/sections", query: space, json: NewSection(projectId: projectId, name: name)))
                sectionId = section.id
            }
            let task: Task = try decode(await send("POST", "api/tasks", query: space, json: NewTask(id: id, title: title, titleSuggestion: suggestion, projectId: place.projectId, sectionId: sectionId, attachments: attachments)))
            guard task.id == id else {
                throw Problem(message: "ProcrastiMate made a task under another id, so a retry would add a second one.", facts: [.init(label: "Task", value: "\(task.id), sent \(id)")])
            }
        }

        private func send(_ method: String, _ path: String, query: [String: String] = [:], json: some Encodable) async throws -> Data {
            try await send(method, path, query: query, body: JSONEncoder().encode(json), type: "application/json")
        }

        private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Data? = nil, type: String? = nil) async throws -> Data {
            var url = apiURL.appending(path: path)
            if !query.isEmpty { url.append(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }) }
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.httpMethod = method
            request.httpBody = body
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("Feedback", forHTTPHeaderField: "User-Agent")
            if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                throw Problem.request(method, url, status: nil, body: nil, error: error)
            }
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                throw Problem.request(method, url, status: nil, body: data, error: Failure.unreadable)
            }
            if status == 401 { throw Problem.request(method, url, status: status, body: data, error: Failure.signedOut) }
            guard (200..<300).contains(status) else {
                struct Body: Decodable { let message: String? }
                let message = (try? JSONDecoder().decode(Body.self, from: data))?.message
                throw Problem.request(method, url, status: status, body: data, error: Failure.server(status: status, message: message))
            }
            return data
        }

        private func decode<T: Decodable>(_ data: Data) throws -> T {
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw Problem(message: Failure.unreadable.localizedDescription, facts: [
                    Problem.Fact(label: "Response", value: String(decoding: data.prefix(2000), as: UTF8.self)),
                    Problem.Fact(label: "Error", value: String(reflecting: error)),
                ])
            }
        }
    }

    /// A task image's two sizes as JPEG, the only format besides WebP that ProcrastiMate stores.
    struct TaskImage: Sendable {
        let id = UUID().uuidString.lowercased()
        let full: Data
        let thumb: Data
        let width: Int
        let height: Int

        /// ProcrastiMate's own clients fit the long side to 2,048 and 320 pixels. A full-length
        /// capture is many times taller than wide, so this fits the width instead, keeping its text
        /// readable. The byte caps are the server's.
        init(_ image: CGImage) throws {
            guard let full = Self.jpeg(image, width: 2048, maxBytes: 1_500_000),
                  let thumb = Self.jpeg(image, width: 320, maxBytes: 200_000)
            else { throw Failure.imageTooLarge }
            (self.full, width, height) = full
            self.thumb = thumb.data
        }

        private static func jpeg(_ image: CGImage, width: Int, maxBytes: Int) -> (data: Data, width: Int, height: Int)? {
            var width = min(width, image.width)
            while width >= 64 {
                let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
                guard let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return nil }
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let scaled = context.makeImage() else { return nil }
                for quality in [0.8, 0.65, 0.5] {
                    let data = NSMutableData()
                    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
                    CGImageDestinationAddImage(destination, scaled, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                    if CGImageDestinationFinalize(destination), data.length <= maxBytes { return (data as Data, width, height) }
                }
                width = width * 3 / 4
            }
            return nil
        }
    }
}

/// Names the task and shows where it goes, the app's one project and section, then hands the post
/// to the outbox and closes.
struct ProcrastimateSheet: View {
    let session: Session
    let close: () -> Void
    @State private var projects = Procrastimate.cachedProjects
    @State private var name: String
    @State private var loading = true
    @State private var loadProblem: Problem?
    @State private var saveProblem: Problem?
    @State private var saving = false
    private let outbox = Outbox.shared
    private let taskTitle: TaskTitle
    private let project: String
    private let section: String?

    init(session: Session, project: String, section: String?, close: @escaping () -> Void) {
        self.session = session
        self.project = project
        self.section = section
        self.close = close
        taskTitle = TaskTitle(session.capture, items: session.items)
        _name = State(initialValue: taskTitle.placeholder)
    }

    static func controller(session: Session, project: String) -> UIViewController {
        let host = UIHostingController<ProcrastimateSheet?>(rootView: nil)
        host.rootView = ProcrastimateSheet(session: session, project: project, section: Feedback.procrastimateSection) { [weak host] in host?.dismiss(animated: true) }
        host.overrideUserInterfaceStyle = .dark
        // The sheet's own background is drawn outside the controller's view, so it needs the style too.
        host.sheetPresentationController?.traitOverrides.userInterfaceStyle = .dark
        host.sheetPresentationController?.detents = [.medium(), .large()]
        return host
    }

    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var found: Result<Procrastimate.Destination, Procrastimate.Failure> { Procrastimate.Destination.find(project: project, section: section, in: projects) }
    private var destination: Procrastimate.Destination? { try? found.get() }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    // Above the rest: an error under a long form went unseen, and a failed post looked like
                    // a spinner that stopped.
                    Group {
                        if let saveProblem { ProblemSection(problem: saveProblem) }
                        if let loadProblem { ProblemSection(problem: loadProblem) }
                        ForEach(outbox.posts) { post in
                            PendingSection(post: post, step: outbox.sending?.id == post.id ? outbox.sending?.step : nil)
                        }
                    }
                    .id("status")
                    Section("Name") {
                        TextField("Task name", text: $name).submitLabel(.done)
                    }
                    Section {
                        if let destination {
                            DestinationRow(destination: destination)
                        } else if loading {
                            Label(project, systemImage: "number").foregroundStyle(.secondary)
                        } else if loadProblem == nil, case let .failure(failure) = found {
                            ProblemRows(problem: Problem(failure))
                        }
                    } header: {
                        HStack {
                            Text("Adds to")
                            if loading { ProgressView().controlSize(.mini) }
                        }
                    }
                }
                .onChange(of: saveProblem) {
                    guard let saveProblem else { return }
                    withAnimation { scroll.scrollTo("status", anchor: .top) }
                    UIAccessibility.post(notification: .announcement, argument: saveProblem.message)
                }
            }
            .navigationTitle("Add to ProcrastiMate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Add", action: save).disabled(title.isEmpty || destination == nil)
                    }
                }
            }
            .disabled(saving)
        }
        .dynamicTypeSize(...EditorView.largestTextSize)
        .interactiveDismissDisabled(saving)
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        do {
            let loaded = try await Procrastimate.Client().projects()
            projects = loaded
            Procrastimate.cachedProjects = loaded
            loadProblem = nil
        } catch {
            let problem = Problem(error)
            // Offline, the cached projects are enough to post, and the outbox sends later.
            guard !problem.retryable || destination == nil else { return }
            loadProblem = problem.with(before: [.init(label: "Step", value: "Loading the projects")], after: environment)
        }
    }

    private var environment: [Problem.Fact] {
        session.capture.environment.map { Problem.Fact(label: $0.name, value: $0.value) }
    }

    /// Everything that needs no connection: the session, the image, and the files on disk. The
    /// outbox does the rest, so the sheet closes at once even offline.
    private func save() {
        guard let destination else { return }
        saving = true
        saveProblem = nil
        let items = session.items
        let place = destination.place
        let title = title
        let naming = title == taskTitle.placeholder ? taskTitle : nil
        let report = Data(session.compactJSON.utf8)
        // A task's file attachment has bytes, so an empty file of the app's has nothing to attach.
        let files = session.files.filter { !$0.data.isEmpty }.map { (attachment: Procrastimate.Attachment(id: UUID().uuidString.lowercased(), name: $0.name, type: $0.type, bytes: $0.data.count), data: $0.data) }
        let environment = environment
        let image = AnnotatedImage.render(session.capture, session.annotations).cgImage
        Task {
            var step = "Reading ProcrastiMate's session"
            do {
                _ = try Procrastimate.Client()
                if report.count > Procrastimate.fileMaxBytes { throw Procrastimate.Failure.fileTooLarge("feedback.json") }
                if let large = files.first(where: { $0.data.count > Procrastimate.fileMaxBytes }) { throw Procrastimate.Failure.fileTooLarge(large.attachment.name ?? "") }
                guard let image else { throw Procrastimate.Failure.imageTooLarge }
                step = "Encoding the image"
                let encoded = try await Task.detached(priority: .userInitiated) { try Procrastimate.TaskImage(image) }.value
                step = "Saving to the outbox"
                let post = PendingPost(
                    id: UUID().uuidString.lowercased(),
                    title: title,
                    naming: naming,
                    place: place,
                    destination: destination.text,
                    image: .init(id: encoded.id, width: encoded.width, height: encoded.height),
                    report: .init(id: UUID().uuidString.lowercased(), name: "feedback.json", type: "application/json", bytes: report.count),
                    files: files.map(\.attachment),
                    createdAt: .now,
                    context: [
                        .init(label: "Place", value: [
                            "\(destination.project.name) (\(destination.project.id))",
                            place.sectionId.map { "\(destination.section ?? "") (\($0))" } ?? place.sectionName.map { "\($0) (new)" },
                            destination.project.owner.map { "shared by \($0.name) (\($0.id))" },
                        ].compactMap { $0 }.joined(separator: " / ")),
                        .init(label: "Image", value: "\(image.width) × \(image.height) px, sent as \(encoded.width) × \(encoded.height) JPEG of \(encoded.full.count) bytes, thumbnail \(encoded.thumb.count) bytes"),
                        .init(label: "Report", value: "\(report.count) bytes"),
                    ] + files.map { .init(label: $0.attachment.name ?? "", value: "\($0.data.count) bytes") } + environment
                )
                try await outbox.add(post, full: encoded.full, thumb: encoded.thumb, report: report, files: files)
                session.shared.formUnion(items)
                session.toast = Toast(text: "Sending to \(destination.text) in ProcrastiMate…")
                close()
            } catch {
                saveProblem = Problem(error).with(before: [.init(label: "Step", value: step)], after: environment)
                saving = false
            }
        }
    }
}

/// The project the post goes to, with its section and who shared it.
private struct DestinationRow: View {
    let destination: Procrastimate.Destination

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(destination.project.name)
                if let section = destination.section {
                    Text(destination.place.sectionName == nil ? section : "\(section) (new)").font(.footnote).foregroundStyle(.secondary)
                }
                if let owner = destination.project.owner {
                    Text("Shared by \(owner.name)").font(.footnote).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: destination.project.systemImage)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A post in the outbox: what it is, where it stands, and its last failure.
private struct PendingSection: View {
    let post: PendingPost
    /// What the outbox is doing with it right now.
    let step: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(post.title).lineLimit(2)
                Text(post.destination).font(.footnote).foregroundStyle(.secondary)
            }
            if let step {
                Label { Text("\(step)…") } icon: { ProgressView() }
            } else if let problem = post.problem {
                ProblemRows(problem: problem)
                if problem.retryable {
                    Label("Sends by itself when it can. Tried \(post.attempts) \(post.attempts == 1 ? "time" : "times").", systemImage: "clock.arrow.circlepath")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if step == nil {
                Button("Retry Now", systemImage: "arrow.clockwise") { Outbox.shared.retryNow(post.id) }
                Button("Discard", systemImage: "trash", role: .destructive) { Outbox.shared.discard(post.id) }
            }
        } header: {
            Text("Waiting to send")
        }
    }
}

/// A failure on its own, in a section of its own.
private struct ProblemSection: View {
    let problem: Problem

    var body: some View {
        Section { ProblemRows(problem: problem) }
    }
}

/// A failure's message, a button that copies it with its facts, and the facts under **Details**.
struct ProblemRows: View {
    let problem: Problem
    @State private var expanded: Bool
    @State private var copied = false

    init(problem: Problem, expanded: Bool = false) {
        self.problem = problem
        _expanded = State(initialValue: expanded)
    }

    var body: some View {
        Label {
            Text(problem.message)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
        // Above the details, which fill a sheet when open: the copy must not need a scroll.
        Button(copied ? "Copied" : "Copy Error", systemImage: copied ? "checkmark" : "doc.on.doc") {
            UIPasteboard.general.string = problem.text
            copied = true
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
        .onChange(of: problem) { (expanded, copied) = (false, false) }
        if !problem.facts.isEmpty {
            DisclosureGroup("Details", isExpanded: $expanded) {
                Text(problem.details)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
#endif
