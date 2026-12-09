#if canImport(UIKit)
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Writes feedback directly into ProcrastiMate's shared App Group inbox (`group.com.stefan.shared`)
/// as one task with the annotated image, `feedback.json`, and each of the app's own files attached.
enum Procrastimate {
    /// The app's `procrastimateProject`, when it names one.
    @MainActor static var project: String? {
        Feedback.procrastimateProject.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether the app's entitlements give it access to `group.com.stefan.shared`. The Share menu
    /// lists ProcrastiMate only then, so an app outside the team never shows an entry that cannot work.
    static var isAvailable: Bool { ProcrastimateBridge.Store.shared() != nil }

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
            else { throw ProcrastimateBridge.Failure.imageTooLarge }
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

/// Names the task and shows where it goes from ProcrastiMate's local catalog, then hands the post
/// directly to the shared App Group inbox and closes — completely offline, with no network calls.
struct ProcrastimateSheet: View {
    let session: Session
    let close: () -> Void
    @State private var catalog: ProcrastimateBridge.Catalog?
    @State private var name: String
    @State private var loadProblem: Problem?
    @State private var saveProblem: Problem?
    @State private var saving = false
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
        let loaded = Self.readCatalog(environment: session.capture.environment.map { Problem.Fact(label: $0.name, value: $0.value) })
        _catalog = State(initialValue: loaded.catalog)
        _loadProblem = State(initialValue: loaded.problem)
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
    private var found: Result<ProcrastimateBridge.Destination, ProcrastimateBridge.Failure>? {
        catalog.map { ProcrastimateBridge.Destination.find(project: project, section: section, in: $0.projects) }
    }
    private var destination: ProcrastimateBridge.Destination? { try? found?.get() }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                Form {
                    Group {
                        if let saveProblem { ProblemSection(problem: saveProblem) }
                        if let loadProblem { ProblemSection(problem: loadProblem) }
                    }
                    .id("status")
                    Section("Name") {
                        TextField("Task name", text: $name).submitLabel(.done)
                    }
                    Section("Adds to") {
                        if let destination {
                            DestinationRow(destination: destination)
                        } else if loadProblem == nil, case let .failure(failure) = found {
                            ProblemRows(problem: Problem(failure))
                        } else {
                            Label(project, systemImage: "number").foregroundStyle(.secondary)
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
                        Button("Add", action: save).disabled(title.isEmpty || destination == nil || catalog == nil)
                    }
                }
            }
            .disabled(saving)
        }
        .dynamicTypeSize(...EditorView.largestTextSize)
        .interactiveDismissDisabled(saving)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            reloadCatalog()
        }
    }

    private func reloadCatalog() {
        let loaded = Self.readCatalog(environment: environment)
        catalog = loaded.catalog
        loadProblem = loaded.problem
    }

    private static func readCatalog(environment: [Problem.Fact]) -> (catalog: ProcrastimateBridge.Catalog?, problem: Problem?) {
        guard let store = ProcrastimateBridge.Store.shared() else {
            return (nil, Problem(ProcrastimateBridge.Failure.unavailable).with(before: [.init(label: "Step", value: "Opening the shared App Group")], after: environment))
        }
        do {
            return (try store.readCatalog(), nil)
        } catch {
            return (nil, Problem(error).with(before: [.init(label: "Step", value: "Reading ProcrastiMate's projects")], after: environment))
        }
    }

    private var environment: [Problem.Fact] {
        session.capture.environment.map { Problem.Fact(label: $0.name, value: $0.value) }
    }

    private func save() {
        guard let catalog, let destination else { return }
        saving = true
        saveProblem = nil
        let items = session.items
        let place = destination.place
        let title = title
        let naming = title == taskTitle.placeholder ? taskTitle : nil
        let report = Data(session.compactJSON.utf8)
        let files = session.files.filter { !$0.data.isEmpty }.map {
            (attachment: ProcrastimateBridge.Attachment(id: UUID().uuidString.lowercased(), name: $0.name, type: $0.type, bytes: $0.data.count), data: $0.data)
        }
        let environment = environment
        let image = AnnotatedImage.render(session.capture, session.annotations).cgImage
        Task {
            var step = "Opening the shared App Group"
            do {
                guard let store = ProcrastimateBridge.Store.shared() else { throw ProcrastimateBridge.Failure.unavailable }
                if report.count > ProcrastimateBridge.fileMaxBytes { throw ProcrastimateBridge.Failure.fileTooLarge("feedback.json") }
                if let large = files.first(where: { $0.data.count > ProcrastimateBridge.fileMaxBytes }) {
                    throw ProcrastimateBridge.Failure.fileTooLarge(large.attachment.name ?? "")
                }
                guard let image else { throw ProcrastimateBridge.Failure.imageTooLarge }
                step = "Encoding the image"
                let encoded = try await Task.detached(priority: .userInitiated) { try Procrastimate.TaskImage(image) }.value
                step = "Writing to ProcrastiMate's inbox"
                let post = ProcrastimateBridge.InboxPost(
                    version: ProcrastimateBridge.schemaVersion,
                    id: UUID().uuidString.lowercased(),
                    accountId: catalog.accountId,
                    title: title,
                    naming: naming,
                    place: place,
                    image: .init(id: encoded.id, width: encoded.width, height: encoded.height),
                    report: .init(id: UUID().uuidString.lowercased(), name: "feedback.json", type: "application/json", bytes: report.count),
                    files: files.map(\.attachment),
                    createdAt: Int64((Date.now.timeIntervalSince1970 * 1000).rounded())
                )
                try await Task.detached(priority: .userInitiated) {
                    try store.enqueue(post, full: encoded.full, thumb: encoded.thumb, report: report, files: files)
                }.value
                // In-process nudge for self-feedback inside ProcrastiMate itself.
                NotificationCenter.default.post(name: ProcrastimateBridge.inboxChangedNotification, object: nil)
                session.shared.formUnion(items)
                session.toast = Toast(
                    text: "Added to \(destination.text) in ProcrastiMate",
                    link: URL(string: "procrastimate://task/\(post.id)")
                )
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
    let destination: ProcrastimateBridge.Destination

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
