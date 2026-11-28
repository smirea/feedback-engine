#if canImport(UIKit)
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
public enum Feedback {
    private(set) static var isShakeEnabled = false

    private enum State {
        case idle
        case capturing
        case editing(Editing)
    }

    /// What closing the editor puts back.
    private struct Editing {
        let overlay: UIWindow
        let previousKey: UIWindow?
        weak var responder: UIResponder?
        let accessibilityHidden: [(window: UIWindow, wasHidden: Bool)]
    }

    private static var providers: [(name: String, value: @MainActor () -> Any)] = []
    private static var state = State.idle
    private static var isPosting = false
    private static var isExporting = false

    /// The webhooks the Share menu lists after its own entries. Choosing one posts the image export
    /// and the JSON export to its `url`, with nothing more to fill in.
    public static var webhooks: [FeedbackWebhook] = []

    /// The Share menu entries that also get a button beside Share, by name, in this order:
    /// `"ProcrastiMate"` or a webhook's `name`. A name the menu does not list is skipped. When `nil`,
    /// the first two of ProcrastiMate and the webhooks get one. `[]` gives none.
    public static var pinned: [String]?

    /// Turns on shake-to-feedback: shaking shows a button that captures the screen and opens
    /// the editor.
    /// Call it once at launch, for example in `App.init`. It also sends ProcrastiMate posts an
    /// earlier run left in the outbox.
    public static func enable() {
        isShakeEnabled = true
        // On the next turn: `App.init` can run before the app can start background work.
        Task { @MainActor in Outbox.shared.start() }
    }

    /// Registers app state to attach to every capture, read when the capture is taken.
    /// Registering a name again replaces the earlier provider.
    public static func context(_ name: String, _ value: @escaping @MainActor () -> Any) {
        providers.removeAll { $0.name == name }
        providers.append((name, value))
    }

    /// Captures the active screen and opens the editor. Does nothing while the editor is open.
    public static func present() {
        Outbox.shared.start()
        guard case .idle = state, let scene = activeScene else { return }
        ShakeButton.hide()
        state = .capturing
        Task { await open(in: scene) }
    }

    private static func open(in scene: UIWindowScene) async {
        let context = providers.map { ContextEntry(name: $0.name, value: Describer.describe($0.value(), limit: 8000)) }
        guard let capture = await Capturer.capture(scene: scene, context: context) else {
            state = .idle
            return
        }
        let responder = UIResponder.current
        scene.windows.forEach { $0.endEditing(true) }

        let previousKey = scene.keyWindow
        let session = Session(capture: capture)
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.rootViewController = UIHostingController(rootView: EditorView(session: session, dismiss: dismiss, share: { share(session, as: $0) }, newWebhook: { edit(nil, session: session) }, showFailure: { show($0, session: session) }))
        // `accessibilityViewIsModal` only hides siblings in the same window, so the app's windows
        // are hidden from VoiceOver and UI automation one by one. The keyboard's windows stay
        // visible for the editor's own text field.
        let hidden = scene.windows.filter { $0 !== window && !Capturer.isSystemWindow($0) }.map { ($0, $0.accessibilityElementsHidden) }
        hidden.forEach { $0.0.accessibilityElementsHidden = true }
        Outbox.shared.onEvent = { [weak session] event in
            switch event {
            case .sent(let post):
                // ProcrastiMate opens `procrastimate://task/<id>` on the task, as it does Notouroboros's links.
                session?.toast = Toast(text: "Added to \(post.destination) in ProcrastiMate", link: URL(string: "procrastimate://task/\(post.id)"))
            case .waiting(let post) where post.attempts == 1:
                session?.toast = Toast(text: "Saved. It goes to ProcrastiMate once the connection is back.")
            case .waiting:
                break
            case .failed(let post):
                guard let problem = post.problem else { break }
                session?.toast = Toast(text: "Couldn't add to ProcrastiMate", failure: .init(problem: problem, post: post.id))
            }
        }
        window.makeKeyAndVisible()
        state = .editing(Editing(overlay: window, previousKey: previousKey, responder: responder, accessibilityHidden: hidden))
        UIAccessibility.post(notification: .screenChanged, argument: window)
    }

    private static func share(_ session: Session, as target: ShareTarget) {
        guard case .editing(let editing) = state, var presenter = editing.overlay.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        if target == .procrastimate {
            presenter.present(ProcrastimateSheet.controller(session: session), animated: true)
            return
        }
        if case .webhook(let index) = target {
            post(session, to: webhooks[index], carrying: .report)
            return
        }
        if case .saved(let id) = target {
            edit(SavedWebhooks.shared.all.first { $0.id == id }, session: session)
            return
        }
        // One export at a time: they write the same `feedback.png` or `feedback.zip` that an open
        // sheet is sharing.
        guard !isExporting else { return }
        isExporting = true
        let capture = session.capture
        let annotations = session.annotations
        let json = target == .image ? nil : session.json
        let items = session.items
        Task {
            defer { isExporting = false }
            var files: [(name: String, data: Data)] = []
            var pasteboard: [[String: Any]] = []
            if target != .data {
                let png = await AnnotatedImage.encoded(capture, annotations, as: .png)
                files.append(("feedback.png", png))
                pasteboard.append([UTType.png.identifier: png])
            }
            if let json {
                files.append(("feedback.json", Data(json.utf8)))
                pasteboard.append([UTType.json.identifier: Data(json.utf8), UTType.utf8PlainText.identifier: json])
            }
            // The editor can close while the image encodes.
            guard case .editing = state, presenter.viewIfLoaded?.window != nil else { return }
            let file = try? target == .zip ? zip(files) : write(files[0])
            let sheet = UIActivityViewController(activityItems: [file ?? files[0].data], applicationActivities: [CopyActivity(items: pasteboard)])
            sheet.excludedActivityTypes = [.copyToPasteboard]
            sheet.completionWithItemsHandler = { _, completed, _, _ in
                if completed { session.shared.formUnion(items) }
            }
            sheet.popoverPresentationController?.sourceView = presenter.view
            presenter.present(sheet, animated: true)
        }
    }

    /// Opens the form for a saved webhook, or for a new one with `nil`. A new one is only saved. An
    /// edited one is saved and the feedback goes to it, since choosing it in Share opened the form.
    private static func edit(_ webhook: SavedWebhook?, session: Session) {
        guard case .editing(let editing) = state, var presenter = editing.overlay.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        let taken = ShareTarget.destinations.filter { $0 != .saved(webhook?.id ?? "") }.map(\.title)
        presenter.present(WebhookForm.controller(webhook: webhook, taken: taken) { saved in
            SavedWebhooks.shared.save(saved)
            if webhook != nil { post(session, to: saved.webhook, carrying: saved.contents) }
        } delete: {
            if let webhook { SavedWebhooks.shared.delete(id: webhook.id) }
        }, animated: true)
    }

    /// A failed ProcrastiMate post in full, from its toast. **Retry** sends the outbox's post again.
    private static func show(_ failure: Toast.Failure, session: Session) {
        guard case .editing(let editing) = state, var presenter = editing.overlay.rootViewController else { return }
        while let presented = presenter.presentedViewController { presenter = presented }
        presenter.present(FailureSheet.controller(name: "ProcrastiMate", problem: failure.problem) { [weak session] in
            session?.toast = Toast(text: "Sending to ProcrastiMate…")
            Outbox.shared.retryNow(failure.post)
        }, animated: true)
    }

    /// Sends the feedback to a webhook. A failure opens a sheet with the reason and **Retry**, which
    /// sends the same post again.
    private static func post(_ session: Session, to webhook: FeedbackWebhook, carrying contents: WebhookContents, retrying earlier: WebhookPost? = nil) {
        guard !isPosting else { return }
        isPosting = true
        let items = session.items
        session.toast = Toast(text: "Sending to \(webhook.name)…")
        let capture = session.capture
        let annotations = session.annotations
        let report = session.compactJSON
        let started = Date.now
        Task {
            defer { isPosting = false }
            var image = Data()
            if earlier == nil, let encoding = contents.imageEncoding {
                image = await AnnotatedImage.encoded(capture, annotations, as: encoding)
            }
            let post = earlier ?? WebhookPost(
                id: UUID().uuidString.lowercased(),
                title: TaskTitle(capture, items: items).placeholder,
                files: contents.files(image: { _ in image }, report: report, environment: capture.environment)
            )
            var step = "Reading the headers and the query"
            do {
                let request = try await webhook.request(post)
                step = "Sending to \(webhook.name)"
                let link = try await FeedbackWebhook.send(request, name: webhook.name)
                session.shared.formUnion(items)
                session.toast = Toast(text: "Sent to \(webhook.name)", link: link)
            } catch {
                session.toast = nil
                let problem = Problem(error).with(
                    before: [
                        .init(label: "Step", value: step),
                        .init(label: "Elapsed", value: "\(String(format: "%.1f", Date.now.timeIntervalSince(started))) s"),
                    ],
                    after: [
                        .init(label: "Post", value: post.id),
                    ] + post.files.map { .init(label: $0.name, value: "\($0.data.count) bytes") }
                        + session.capture.environment.map { .init(label: $0.name, value: $0.value) }
                )
                guard case .editing(let editing) = state, var presenter = editing.overlay.rootViewController else { return }
                while let presented = presenter.presentedViewController { presenter = presented }
                presenter.present(FailureSheet.controller(name: webhook.name, problem: problem) {
                    self.post(session, to: webhook, carrying: contents, retrying: post)
                }, animated: true)
            }
        }
    }

    private static func write(_ file: (name: String, data: Data)) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: file.name)
        try file.data.write(to: url)
        return url
    }

    /// Foundation has no zip writer, but coordinating a read of a folder `forUploading` hands over
    /// a zip of it.
    private static func zip(_ files: [(name: String, data: Data)]) throws -> URL {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: "feedback")
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try file.data.write(to: folder.appending(path: file.name)) }
        let zip = manager.temporaryDirectory.appending(path: "feedback.zip")
        var coordination: NSError?
        var copy: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordination) { zipped in
            do {
                try? manager.removeItem(at: zip)
                try manager.copyItem(at: zipped, to: zip)
            } catch {
                copy = error
            }
        }
        if let error = coordination ?? copy { throw error }
        return zip
    }

    static func dismiss() {
        Outbox.shared.onEvent = nil
        if case .editing(let editing) = state {
            editing.overlay.isHidden = true
            for (window, wasHidden) in editing.accessibilityHidden { window.accessibilityElementsHidden = wasHidden }
            editing.previousKey?.makeKey()
            editing.responder?.becomeFirstResponder()
            UIAccessibility.post(notification: .screenChanged, argument: nil)
        }
        state = .idle
    }

    static func shaken() {
        guard case .idle = state, let scene = activeScene else { return }
        ShakeButton.show(in: scene)
    }

    private static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

extension UIResponder {
    /// The first responder, from UIKit's own lookup. Walking every view of every window to find it
    /// took seconds on a large SwiftUI screen, with the app frozen.
    static var current: UIResponder? {
        FirstResponder.found = nil
        UIApplication.shared.sendAction(#selector(feedbackReportFirstResponder), to: nil, from: nil, for: nil)
        return FirstResponder.found
    }

    @objc private func feedbackReportFirstResponder() { FirstResponder.found = self }
}

@MainActor
private enum FirstResponder {
    static weak var found: UIResponder?
}

@MainActor
enum ShareTarget: Hashable {
    case image
    /// `feedback.json`.
    case data
    /// `feedback.png` and `feedback.json` in one `feedback.zip`.
    case zip
    case procrastimate
    /// One of `Feedback.webhooks`, by its place in the list.
    case webhook(Int)
    /// A webhook saved in the editor, by its `id`.
    case saved(String)

    /// What the Share menu lists: the destinations without a button of their own, then the exports.
    static var available: [ShareTarget] {
        let pinned = pinned
        return destinations.filter { !pinned.contains($0) } + [.image, .data, .zip]
    }

    /// The destinations that get a button beside Share instead of a menu entry: the ones `Feedback.pinned`
    /// names, in its order, or the first two without it.
    static var pinned: [ShareTarget] {
        guard let names = Feedback.pinned else { return Array(destinations.prefix(2)) }
        return names.flatMap { name in destinations.filter { $0.title == name } }
    }

    /// ProcrastiMate, only in an app that can reach it, then the webhooks with GitHub's icon, then the
    /// app's other webhooks in its order, then the ones saved in the editor in the order they were added.
    static var destinations: [ShareTarget] {
        let github = Feedback.webhooks.indices.filter { Feedback.webhooks[$0].image == Feedback.githubIcon }
        let others = Feedback.webhooks.indices.filter { !github.contains($0) }
        return (Procrastimate.isAvailable ? [.procrastimate] : []) + (github + others).map { .webhook($0) }
            + SavedWebhooks.shared.all.map { .saved($0.id) }
    }

    var title: String {
        switch self {
        case .image: "Image"
        case .data: "Data"
        case .zip: "Image + Data"
        case .procrastimate: "ProcrastiMate"
        case .webhook(let index): Feedback.webhooks[index].name
        case .saved(let id): SavedWebhooks.shared.all.first { $0.id == id }?.name ?? ""
        }
    }

    /// ProcrastiMate's icon, or the image a webhook came with.
    var image: Image? {
        switch self {
        case .procrastimate: Image(uiImage: ProcrastimateIcon.image)
        case .webhook(let index): Feedback.webhooks[index].image
        case .image, .data, .zip, .saved: nil
        }
    }

    /// The icon of an entry without an image of its own.
    var systemImage: String {
        switch self {
        case .image: "photo"
        case .data: "curlybraces"
        case .zip: "doc.zipper"
        case .procrastimate, .webhook, .saved: "paperplane"
        }
    }
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake, Feedback.isShakeEnabled {
            Feedback.shaken()
            return
        }
        super.motionEnded(motion, with: event)
    }
}
#endif

