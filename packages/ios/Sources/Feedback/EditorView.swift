#if canImport(UIKit)
import SwiftUI
import UIKit

struct EditorView: View {
    /// Past this size the panel leaves no room for the screenshot.
    static let largestTextSize = DynamicTypeSize.xxxLarge

    @Bindable var session: Session
    let dismiss: () -> Void
    let share: (ShareTarget) -> Void
    let newWebhook: () -> Void
    let showFailure: (Toast.Failure) -> Void
    @State private var confirmsClose = false
    /// The panel's first height. The screenshot's scale stays fixed to it, so the picture does not
    /// jump as the panel grows with a selection or a longer draft.
    @State private var panelHeight: CGFloat = 0
    @State private var panelTop: CGFloat = 0
    /// The editor's height above the keyboard, which the feedback field grows into up to 60%.
    @State private var height: CGFloat = 0
    @FocusState private var composing: Bool

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScreenshotCanvas(session: session, panelHeight: panelHeight, panelTop: panelTop)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if let toast = session.toast {
                            Button {
                                if let link = toast.link { UIApplication.shared.open(link) }
                                if let failure = toast.failure { showFailure(failure) }
                                session.toast = nil
                            } label: {
                                HStack(spacing: 6) {
                                    if let failure = toast.failure {
                                        Label {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(toast.text)
                                                Text(failure.problem.message).font(.footnote).lineLimit(2)
                                            }
                                        } icon: {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                        }
                                        Image(systemName: "chevron.right").accessibilityHidden(true)
                                    } else {
                                        Label(toast.text, systemImage: "checkmark.circle.fill")
                                        if toast.link != nil { Image(systemName: "arrow.up.forward.app").accessibilityHidden(true) }
                                    }
                                }
                                .font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.leading)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                // A toast of one line is as tall as twice the radius, so it stays a capsule.
                                .background(toast.failure == nil ? .green.opacity(0.9) : .red.opacity(0.9), in: RoundedRectangle(cornerRadius: 20))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(toast.failure != nil ? "Shows the error" : toast.link != nil ? "Opens the link" : "")
                            .padding(.top, 8)
                            .padding(.horizontal, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .task(id: toast) {
                                UIAccessibility.post(notification: .announcement, argument: toast.failure.map { "\(toast.text). \($0.problem.message)" } ?? toast.text)
                                // A failure stays until it is tapped: it is the only place that says a post did not land.
                                guard toast.failure == nil else { return }
                                // A toast that replaces this one cancels the sleep, and must not be cleared in its place.
                                guard (try? await Task.sleep(for: .seconds(toast.link == nil ? 3 : 5))) != nil else { return }
                                session.toast = nil
                            }
                        }
                    }
                    .animation(.snappy, value: session.toast)
                    .ignoresSafeArea(.keyboard)
                TargetPanel(session: session, composing: $composing, maxFieldHeight: height * 0.6)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                        if panelHeight == 0 { panelHeight = $0.height }
                        panelTop = $0.minY
                    }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(Color(white: 0.08).ignoresSafeArea())
            .alert("Discard feedback?", isPresented: $confirmsClose) {
                Button("Discard", role: .destructive, action: dismiss)
                Button("Keep Editing", role: .cancel) {}
            } message: {
                let count = session.unshared.count
                Text(count == 0 ? "Closing discards the feedback you're typing." : "Closing discards \(Self.items(count)) you haven't shared.")
            }
            .navigationTitle("Feedback")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { actions }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...EditorView.largestTextSize)
    }

    @ToolbarContentBuilder
    private var actions: some ToolbarContent {
        let pinned = ShareTarget.pinned
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") {
                if session.isTyping || !session.unshared.isEmpty { confirmsClose = true } else { dismiss() }
            }
        }
        if !pinned.isEmpty {
            ToolbarItemGroup(placement: .topBarTrailing) {
                shareMenu
                // Disable the group together. Individual toolbar items in a ForEach can stay
                // disabled after the keyboard sends them to overflow and back.
                ForEach(pinned.dropFirst(), id: \.self) { target in
                    destination(target)
                }
                .disabled(session.items.isEmpty)
            }
        }
        ToolbarItem(placement: mainPlacement) {
            if let first = pinned.first {
                destination(first).disabled(session.items.isEmpty)
            } else {
                shareMenu
            }
        }
    }

    private var shareMenu: some View {
        ShareMenu(share: share, newWebhook: newWebhook)
            .disabled(session.items.isEmpty)
    }

    private var mainPlacement: ToolbarItemPlacement {
        #if compiler(>=6.4)
        if #available(iOS 27, *) { return .topBarPinnedTrailing }
        #endif
        return .primaryAction
    }

    private func destination(_ target: ShareTarget) -> some View {
        Button {
            composing = false
            share(target)
        } label: {
            target.label
        }
    }

    private static func items(_ count: Int) -> String {
        count == 1 ? "1 item" : "\(count) items"
    }
}

/// The screenshot scrolls behind the panel, so a full-length capture can be read end to end and
/// the bottom stays reachable while the keyboard is up. The scale fits the part that was on
/// screen, keeping a normal capture fully in view, and a pinch zooms in on small targets.
private struct ScreenshotCanvas: View {
    let session: Session
    let panelHeight: CGFloat
    let panelTop: CGFloat
    @State private var zoom = ZoomLevel()
    @State private var liveStroke = LiveStrokeHost()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            let capture = session.capture
            let widthFit = (proxy.size.width - 24) / capture.screen.width
            // Keep small targets tappable, but don't force a cover-screen capture to fill half
            // the unfolded display at the expense of the rows at the bottom.
            let minimumScale = min(widthFit, 1) / 2
            let scale = max(min(widthFit, (proxy.size.height - panelHeight - 16) / capture.visible.height), minimumScale, 0.05)
            let size = CGSize(width: capture.screen.width * scale, height: capture.screen.height * scale)
            let bottom = max(proxy.frame(in: .global).maxY - panelTop, panelHeight) + 8
            ZoomableScroll(
                contentSize: size, top: 8, bottom: bottom, initialOffset: capture.visible.minY * scale, zoom: zoom,
                isDrawing: session.isDrawing, scale: scale, captureSize: capture.screen,
                activeColor: Palette.uiColor(session.drawColorIndex),
                liveStroke: liveStroke,
                onCommitStroke: { session.addStroke($0) },
                content: canvas(size: size, scale: scale).dynamicTypeSize(dynamicTypeSize)
            )
            .overlay(alignment: .bottomTrailing) {
                if !session.undoableStrokes.isEmpty {
                    Button {
                        session.undoStroke()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Color(white: 0.14).opacity(0.92), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Undo stroke")
                    .padding(.trailing, 12)
                    .padding(.bottom, max(0, proxy.frame(in: .global).maxY - panelTop) + 8)
                }
            }
        }
    }

    private func canvas(size: CGSize, scale: CGFloat) -> some View {
        let capture = session.capture
        let target = session.target
        let zoom = zoom.scale
        let screenBounds = CGRect(origin: .zero, size: capture.screen)
        let isDrawing = session.isDrawing
        let screenNoteIDs = session.items.filter { $0.target == 0 && $0.strokes.isEmpty }.map(\.id)
        return ZStack(alignment: .topLeading) {
            Image(decorative: capture.image, scale: capture.scale)
                .resizable()
                .frame(width: size.width, height: size.height)
            ForEach(session.similar, id: \.self) { id in
                BoxOutline(frame: capture.nodes[id].frame, scale: scale, zoom: zoom, color: .yellow.opacity(0.5), lineWidth: 1, fill: .yellow.opacity(0.08))
            }
            ForEach(session.items) { item in
                if item.target > 0 || screenNoteIDs.first == item.id {
                    BoxOutline(frame: capture.nodes[item.target].frame, scale: scale, zoom: zoom, color: Palette.color(item.number - 1))
                }
            }
            ForEach(session.visibleReferences.filter(\.strokes.isEmpty), id: \.self) { reference in
                BoxOutline(frame: capture.nodes[reference.target].frame, scale: scale, zoom: zoom, color: Palette.color(reference.number - 1))
            }
            if target.kind != .screen {
                BoxOutline(frame: target.frame, scale: scale, zoom: zoom, color: .yellow, lineWidth: 2)
            }
            if let reference = session.referenceTarget {
                BoxOutline(frame: reference.frame, scale: scale, zoom: zoom, color: .cyan, lineWidth: 2, fill: .cyan.opacity(0.12))
            }
            ForEach(session.items) { item in
                let strokes = item.id == session.editing?.id ? session.strokes : item.strokes
                if !strokes.isEmpty {
                    StrokesOverlay(strokes: strokes, scale: scale, color: Palette.color(item.number - 1))
                }
            }
            if session.editing == nil && !session.strokes.isEmpty {
                StrokesOverlay(strokes: session.strokes, scale: scale, color: Palette.color(session.activeColorIndex))
            }
            ForEach(session.visibleReferences.filter { !$0.strokes.isEmpty }, id: \.self) { reference in
                StrokesOverlay(strokes: reference.strokes, scale: scale, color: Palette.color(reference.number - 1))
            }
            LiveStrokeView(host: liveStroke)
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
            ForEach(session.items) { item in
                if item.target == 0 && !item.strokes.isEmpty {
                    let strokes = item.id == session.editing?.id ? session.strokes : item.strokes
                    if let center = Strokes.badgeCenter(of: strokes, within: screenBounds) {
                        DrawingBadge(
                            number: item.number,
                            color: Palette.color(item.number - 1),
                            center: CGPoint(x: center.x * scale, y: center.y * scale),
                            zoom: zoom,
                            isActive: item.id == session.editing?.id,
                            interactive: !isDrawing && !session.isReferencing,
                            label: "Edit item \(item.number), drawing"
                        ) {
                            session.editItem(item.id)
                        }
                    }
                } else if let noteIndex = screenNoteIDs.firstIndex(of: item.id) {
                    DrawingBadge(
                        number: item.number,
                        color: Palette.color(item.number - 1),
                        center: CGPoint(x: (10 + CGFloat(noteIndex) * 22) / zoom, y: 10 / zoom),
                        zoom: zoom,
                        isActive: item.id == session.editing?.id,
                        interactive: !isDrawing && !session.isReferencing,
                        label: "Edit item \(item.number), \(capture.nodes[item.target].title)"
                    ) {
                        session.editItem(item.id)
                    }
                } else {
                    BoxBadge(frame: capture.nodes[item.target].frame, scale: scale, zoom: zoom, color: Palette.color(item.number - 1), number: item.number)
                }
            }
            ForEach(session.visibleReferences, id: \.self) { reference in
                let frame = Strokes.bounds(of: reference.strokes) ?? capture.nodes[reference.target].frame
                BoxTag(frame: frame, scale: scale, zoom: zoom, color: Palette.color(reference.number - 1), tag: reference.tag)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
        .onTapGesture { location in
            session.pick(at: CGPoint(x: location.x / scale, y: location.y / scale))
        }
        .accessibilityElement()
        .accessibilityLabel("Screenshot")
        .accessibilityHint(isDrawing ? "Drag to draw on the screenshot. Pinch with two fingers to zoom." : "Tap a component to give it feedback. Pinch to zoom.")
        .accessibilityAddTraits(.allowsDirectInteraction)
    }
}

/// Holds the live stroke's `CAShapeLayer`s inside the SwiftUI canvas stack (above boxes, below badges)
/// so active strokes draw at 120 Hz without touching `@Observable`.
@MainActor
private final class LiveStrokeHost {
    let casing = CAShapeLayer()
    let ink = CAShapeLayer()

    init() {
        for layer in [casing, ink] {
            layer.fillColor = nil
            layer.lineCap = .round
            layer.lineJoin = .round
        }
        casing.strokeColor = UIColor.white.withAlphaComponent(Strokes.casingAlpha).cgColor
    }

    func style(scale: CGFloat, color: UIColor) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        casing.lineWidth = Strokes.casingWidth * scale
        ink.lineWidth = Strokes.width * scale
        ink.strokeColor = color.cgColor
        CATransaction.commit()
    }

    func setPath(_ path: CGPath?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        casing.path = path
        ink.path = path
        CATransaction.commit()
    }
}

private struct LiveStrokeView: UIViewRepresentable {
    let host: LiveStrokeHost

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.layer.addSublayer(host.casing)
        view.layer.addSublayer(host.ink)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// The zoom the boxes divide their strokes by, so outlines stay thin when zoomed in. It updates
/// when a pinch ends, not on every frame of it.
@MainActor @Observable
private final class ZoomLevel {
    var scale: CGFloat = 1
}

/// A `UIScrollView`, because SwiftUI's `ScrollView` can't zoom around the pinch. The SwiftUI
/// canvas is hosted at its unzoomed size, so tap locations stay in screenshot coordinates.
private struct ZoomableScroll<Content: View>: UIViewRepresentable {
    let contentSize: CGSize
    let top: CGFloat
    let bottom: CGFloat
    let initialOffset: CGFloat
    let zoom: ZoomLevel
    let isDrawing: Bool
    let scale: CGFloat
    let captureSize: CGSize
    let activeColor: UIColor
    let liveStroke: LiveStrokeHost
    let onCommitStroke: ([CGPoint]) -> Void
    let content: Content

    func makeCoordinator() -> Coordinator {
        Coordinator(host: UIHostingController(rootView: content), zoom: zoom, liveStroke: liveStroke, onCommitStroke: onCommitStroke)
    }

    func makeUIView(context: Context) -> CanvasScrollView {
        let scroll = CanvasScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.keyboardDismissMode = .none
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.backgroundColor = .clear
        let host = context.coordinator.host
        host.view.backgroundColor = .clear
        host.sizingOptions = []
        scroll.addSubview(host.view)
        scroll.canvas = host.view
        context.coordinator.attachDrawing(to: scroll)
        return scroll
    }

    func updateUIView(_ scroll: CanvasScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onCommitStroke = onCommitStroke
        coordinator.scale = scale
        coordinator.captureSize = captureSize
        coordinator.activeColor = activeColor
        let host = coordinator.host
        host.rootView = content
        if scroll.baseSize != contentSize {
            let zoom = scroll.zoomScale
            // The panel's first measurement and folding the device both change the canvas scale.
            // Keep the same screenshot point at the top instead of keeping the old pixel offset.
            let offset = scroll.pendingOffset ?? (scroll.contentOffset.y + scroll.contentInset.top)
            let scaledOffset = scroll.baseSize.height > 0 ? offset * contentSize.height / scroll.baseSize.height : initialOffset
            scroll.zoomScale = 1
            host.view.frame = CGRect(origin: .zero, size: contentSize)
            scroll.contentSize = contentSize
            scroll.baseSize = contentSize
            scroll.zoomScale = zoom
            scroll.pendingOffset = scaledOffset
        }
        coordinator.updateDrawing(on: scroll, enabled: isDrawing)
        scroll.margins = (top, bottom)
        scroll.setNeedsLayout()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let host: UIHostingController<Content>
        let zoom: ZoomLevel
        let liveStroke: LiveStrokeHost
        var onCommitStroke: ([CGPoint]) -> Void
        var scale: CGFloat = 1
        var captureSize: CGSize = .zero
        var activeColor: UIColor = .red
        private let strokeRecognizer = StrokeGestureRecognizer()
        private var rawPoints: [CGPoint] = []
        private weak var scrollView: UIScrollView?

        init(host: UIHostingController<Content>, zoom: ZoomLevel, liveStroke: LiveStrokeHost, onCommitStroke: @escaping ([CGPoint]) -> Void) {
            self.host = host
            self.zoom = zoom
            self.liveStroke = liveStroke
            self.onCommitStroke = onCommitStroke
            super.init()
        }

        func attachDrawing(to scroll: CanvasScrollView) {
            scrollView = scroll
            strokeRecognizer.targetView = host.view
            strokeRecognizer.delegate = self
            strokeRecognizer.cancelsTouchesInView = false
            strokeRecognizer.isEnabled = false
            strokeRecognizer.shouldBegin = { [weak scroll] in
                guard let scroll else { return false }
                return !scroll.isDragging && !scroll.isZooming
            }
            strokeRecognizer.onBegan = { [weak self] point in
                self?.rawPoints = []
                self?.append([point], forceLast: true)
            }
            strokeRecognizer.onMoved = { [weak self] points in
                self?.append(points, forceLast: false)
            }
            strokeRecognizer.onEnded = { [weak self] finalPoint in
                guard let self else { return }
                if let finalPoint { self.append([finalPoint], forceLast: true) }
                let points = self.rawPoints
                self.clearLive()
                self.onCommitStroke(points)
            }
            strokeRecognizer.onCancelled = { [weak self] in
                self?.clearLive()
            }
            scroll.addGestureRecognizer(strokeRecognizer)
        }

        func updateDrawing(on scroll: CanvasScrollView, enabled: Bool) {
            scroll.panGestureRecognizer.minimumNumberOfTouches = enabled ? 2 : 1
            if strokeRecognizer.isEnabled != enabled {
                strokeRecognizer.isEnabled = enabled
                if !enabled { clearLive() }
            }
            liveStroke.style(scale: scale, color: activeColor)
        }

        private func append(_ canvasPoints: [CGPoint], forceLast: Bool) {
            guard scale > 0 else { return }
            for (index, point) in canvasPoints.enumerated() {
                let clamped = CGPoint(
                    x: min(max(point.x / scale, 0), captureSize.width),
                    y: min(max(point.y / scale, 0), captureSize.height)
                )
                let isLast = forceLast && index == canvasPoints.count - 1
                if let last = rawPoints.last {
                    if isLast {
                        if last != clamped { rawPoints.append(clamped) }
                    } else if hypot(clamped.x - last.x, clamped.y - last.y) >= 1.5 {
                        rawPoints.append(clamped)
                    }
                } else {
                    rawPoints.append(clamped)
                }
            }
            liveStroke.setPath(Strokes.cgPath(rawPoints.map(StrokePoint.init), scale: scale))
        }

        private func clearLive() {
            rawPoints = []
            liveStroke.setPath(nil)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === strokeRecognizer, let scroll = scrollView else { return false }
            return otherGestureRecognizer === scroll.panGestureRecognizer || otherGestureRecognizer === scroll.pinchGestureRecognizer
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { scrollView.setNeedsLayout() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            zoom.scale = scale
        }
    }
}

/// Captures 1-finger freehand strokes starting immediately on `touchesBegan` (unlike `UIPanGestureRecognizer`,
/// which drops the first ~10pt) and cancels cleanly if a second finger lands for 2-finger pan/pinch.
private final class StrokeGestureRecognizer: UIGestureRecognizer {
    weak var targetView: UIView?
    var shouldBegin: (() -> Bool)?
    var onBegan: ((CGPoint) -> Void)?
    var onMoved: (([CGPoint]) -> Void)?
    var onEnded: ((CGPoint?) -> Void)?
    var onCancelled: (() -> Void)?
    private var trackedTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let activeTouches = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if trackedTouch != nil || activeTouches > 1 || shouldBegin?() == false {
            cancel()
            return
        }
        guard let touch = touches.first, let view = targetView else {
            state = .failed
            return
        }
        let location = touch.location(in: view)
        guard view.bounds.contains(location) else {
            state = .failed
            return
        }
        trackedTouch = touch
        state = .began
        onBegan?(location)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch, touches.contains(trackedTouch), let view = targetView else { return }
        let samples = (event.coalescedTouches(for: trackedTouch) ?? [trackedTouch]).map { $0.location(in: view) }
        state = .changed
        onMoved?(samples)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch, touches.contains(trackedTouch), let view = targetView else { return }
        let samples = (event.coalescedTouches(for: trackedTouch) ?? [trackedTouch]).map { $0.location(in: view) }
        if samples.count > 1 { onMoved?(Array(samples.dropLast())) }
        self.trackedTouch = nil
        state = .ended
        onEnded?(samples.last)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let trackedTouch, touches.contains(trackedTouch) else { return }
        cancel()
    }

    override func reset() {
        trackedTouch = nil
        super.reset()
    }

    private func cancel() {
        trackedTouch = nil
        state = (state == .began || state == .changed) ? .cancelled : .failed
        onCancelled?()
    }
}

/// Centres the canvas when it is smaller than the view, keeps the margins above and below it, and
/// opens at the part of the capture that was on screen.
private final class CanvasScrollView: UIScrollView {
    weak var canvas: UIView?
    var baseSize = CGSize.zero
    var margins: (top: CGFloat, bottom: CGFloat) = (0, 0)
    var pendingOffset: CGFloat?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let canvas, bounds.height > 0 else { return }
        let size = canvas.frame.size
        let room = bounds.height - margins.top - margins.bottom
        let inset = UIEdgeInsets(
            top: margins.top + max((room - size.height) / 2, 0),
            left: max((bounds.width - size.width) / 2, 0),
            bottom: margins.bottom,
            right: max((bounds.width - size.width) / 2, 0)
        )
        if contentInset != inset { contentInset = inset }
        if let offset = pendingOffset, size.height > 0 {
            pendingOffset = nil
            let highest = max(size.height + inset.bottom - bounds.height, -inset.top)
            contentOffset = CGPoint(x: -inset.left, y: min(max(offset - inset.top, -inset.top), highest))
        }
    }
}

private struct BoxOutline: View {
    let frame: CGRect
    let scale: CGFloat
    var zoom: CGFloat = 1
    let color: Color
    var lineWidth: CGFloat = 1.5
    var fill: Color = .clear

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(fill)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth / zoom, dash: [4 / zoom, 3 / zoom]))
            .frame(width: max(frame.width * scale, 4), height: max(frame.height * scale, 4))
            .offset(x: frame.minX * scale, y: frame.minY * scale)
            .allowsHitTesting(false)
    }
}

private struct BoxBadge: View {
    let frame: CGRect
    let scale: CGFloat
    var zoom: CGFloat = 1
    let color: Color
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .frame(minWidth: 16, minHeight: 16)
            .background(color, in: Circle())
            .scaleEffect(1 / zoom, anchor: .topLeading)
            .offset(x: frame.minX * scale - 6 / zoom, y: frame.minY * scale - 6 / zoom)
            .allowsHitTesting(false)
    }
}

private struct BoxTag: View {
    let frame: CGRect
    let scale: CGFloat
    var zoom: CGFloat = 1
    let color: Color
    let tag: String

    var body: some View {
        Color.clear
            .frame(width: max(frame.width * scale, 4), height: max(frame.height * scale, 4))
            .overlay(alignment: .topTrailing) {
                Text(tag)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(color, in: RoundedRectangle(cornerRadius: 3))
                    .scaleEffect(1 / zoom, anchor: .topTrailing)
                    .offset(x: 6 / zoom, y: -6 / zoom)
            }
            .offset(x: frame.minX * scale, y: frame.minY * scale)
            .allowsHitTesting(false)
    }
}

private struct StrokesOverlay: View {
    let strokes: [Stroke]
    let scale: CGFloat
    let color: Color

    var body: some View {
        let paths = strokes.compactMap { Strokes.cgPath($0, scale: scale).map(Path.init) }
        ZStack {
            ForEach(paths.indices, id: \.self) { index in
                paths[index]
                    .stroke(Color.white.opacity(Strokes.casingAlpha), style: StrokeStyle(lineWidth: Strokes.casingWidth * scale, lineCap: .round, lineJoin: .round))
            }
            ForEach(paths.indices, id: \.self) { index in
                paths[index]
                    .stroke(color, style: StrokeStyle(lineWidth: Strokes.width * scale, lineCap: .round, lineJoin: .round))
            }
        }
        .allowsHitTesting(false)
    }
}

private struct DrawingBadge: View {
    let number: Int
    let color: Color
    let center: CGPoint
    let zoom: CGFloat
    let isActive: Bool
    let interactive: Bool
    let label: String
    let action: () -> Void

    var body: some View {
        let badge = Text("\(number)")
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(color, in: Capsule())
            .overlay(Capsule().strokeBorder(.white, lineWidth: 1.5))
            .overlay(Capsule().strokeBorder(isActive ? Color.yellow : .clear, lineWidth: 2).padding(-2))
            .scaleEffect(1 / zoom)
            .frame(width: 44 / zoom, height: 44 / zoom)
            .contentShape(Rectangle())
        Group {
            if interactive {
                Button(action: action) { badge }
                    .buttonStyle(.plain)
                    .accessibilityLabel(label)
            } else {
                badge.allowsHitTesting(false)
            }
        }
        .position(center)
    }
}

private struct TargetPanel: View {
    @Bindable var session: Session
    var composing: FocusState<Bool>.Binding
    let maxFieldHeight: CGFloat
    @ScaledMetric(relativeTo: .body) private var lineHeight = UIFont.preferredFont(
        forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).lineHeight

    var body: some View {
        let target = session.target
        VStack(alignment: .leading, spacing: 10) {
            if session.path.count > 1 {
                Chain(session: session)
            } else {
                Text(session.mode == .draw ? "Draw on the screenshot, or type @ to reference an element or a drawing." : "Tap the screenshot to pick a component.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if session.isReferencing || session.drawingReference != nil {
                ReferencePicker(session: session)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if let editing = session.editing {
                    Text("\(editing.number)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Palette.color(editing.number - 1), in: Circle())
                        .padding(.bottom, 8)
                        .accessibilityLabel("Editing item \(editing.number)")
                }
                HStack(alignment: .bottom, spacing: 6) {
                    TextField(
                        target.id == 0 && !session.strokes.isEmpty ? "Describe the drawing…" : "Feedback on \(target.name)…",
                        text: $session.text,
                        axis: .vertical
                    )
                        .lineLimit(1...max(Int((maxFieldHeight - 16) / lineHeight), 1))
                        .focused(composing)
                        .accessibilityLabel("Feedback text")
                    if let editing = session.editing {
                        clear("Remove item \(editing.number)")
                    } else if !session.text.isEmpty || !session.strokes.isEmpty {
                        clear("Clear feedback")
                    }
                    Button {
                        session.finishDrawingReference()
                        session.mode = session.mode == .draw ? .select : .draw
                    } label: {
                        Image(systemName: "pencil")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(session.mode == .draw ? .white : .secondary)
                            .frame(width: 28, height: 28)
                            .background(
                                session.mode == .draw ? Palette.color(session.activeColorIndex) : Color.clear,
                                in: Circle()
                            )
                            .frame(minWidth: 30, minHeight: lineHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(session.mode == .draw ? "Switch to select mode" : "Switch to draw mode")
                    .accessibilityAddTraits(session.mode == .draw ? .isSelected : [])
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(Color(white: 0.18), in: RoundedRectangle(cornerRadius: 18))
                Button(
                    session.editing == nil ? "Add feedback" : "Save feedback",
                    systemImage: session.editing == nil ? "arrow.up.circle.fill" : "checkmark.circle.fill"
                ) {
                    session.submit()
                    composing.wrappedValue = false
                }
                    .labelStyle(.iconOnly)
                    .font(.title)
                    .disabled(!session.canSubmit)
            }
            if !session.items.isEmpty {
                ItemList(session: session)
            }
        }
        .padding(16)
        .background(Color(white: 0.12))
    }

    private func clear(_ label: String) -> some View {
        Button(label, systemImage: "xmark.circle.fill") {
            withAnimation(.snappy) { session.discard() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .frame(minWidth: 30, minHeight: lineHeight)
        .contentShape(Rectangle())
    }
}

/// Shown while the text ends in `@`: a hint and a Draw button until a tap picks a node, then that
/// node with buttons to move up or down its path and to insert it. After Draw, a drag draws the
/// reference, and the first stroke writes its token, then later strokes add to it until Done.
private struct ReferencePicker: View {
    let session: Session

    var body: some View {
        HStack(spacing: 8) {
            if let drawing = session.drawingReference {
                Text(drawing.tag)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 18)
                    .background(Palette.color(drawing.number - 1), in: RoundedRectangle(cornerRadius: 3))
                    .accessibilityLabel("Drawing \(drawing.tag)")
                Text("Keep drawing to add to it.")
                    .font(.subheadline)
                    .foregroundStyle(.cyan)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button("Done") { session.finishDrawingReference() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.cyan)
                    .font(.subheadline.weight(.semibold))
            } else if session.drawsReference {
                Label("Draw on the screenshot to reference the drawing", systemImage: "at")
                    .font(.subheadline)
                    .foregroundStyle(.cyan)
                Spacer(minLength: 0)
                Button("Pick instead") { session.drawReference(false) }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .font(.subheadline.weight(.semibold))
            } else if let node = session.referenceTarget {
                let path = session.referencePath
                let level = min(session.referenceLevel, path.count - 1)
                Button("Select parent", systemImage: "chevron.up") { session.stepReference(to: level + 1) }
                    .labelStyle(.iconOnly)
                    .disabled(level + 1 >= path.count)
                Button("Select child", systemImage: "chevron.down") { session.stepReference(to: level - 1) }
                    .labelStyle(.iconOnly)
                    .disabled(level == 0)
                Text(node.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.cyan)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button("Insert") { session.insertReference() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.cyan)
                    .font(.subheadline.weight(.semibold))
            } else {
                Label(session.items.contains { $0.target > 0 } ? "Tap an element or an item, or" : "Tap an element, or", systemImage: "at")
                    .font(.subheadline)
                    .foregroundStyle(.cyan)
                Spacer(minLength: 0)
                Button("Draw", systemImage: "pencil") { session.drawReference(true) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(.cyan)
                    .font(.subheadline.weight(.semibold))
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .frame(minHeight: 34)
    }
}

/// Every item under the field. Tapping one edits it, or picks it while the text ends in `@`. It
/// starts closed on a phone, where it would cover the screenshot.
private struct ItemList: View {
    let session: Session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isOpen: Bool?

    var body: some View {
        let open = isOpen ?? (sizeClass == .regular)
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy) { isOpen = !open }
            } label: {
                HStack(spacing: 4) {
                    Text(session.items.count == 1 ? "1 item" : "\(session.items.count) items")
                    Image(systemName: "chevron.down")
                        .font(.caption2.bold())
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(session.items) { item in
                            row(item)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: sizeClass == .regular ? 360 : 220)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ item: FeedbackItem) -> some View {
        let number = item.number
        let title = session.capture.nodes[item.target].title
        let isReferenced = item.target > 0 && item.target == session.referenceTarget?.id
        let isDisabled = session.isReferencing && item.target == 0
        let border: Color = isReferenced ? .cyan : item.id == session.editing?.id ? .yellow : .clear
        return SwipeToRemove {
            guard !isDisabled else { return }
            if session.isReferencing { session.pickReference(item.target) } else { session.editItem(item.id) }
        } remove: {
            session.remove(item.id)
        } content: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Palette.color(item.number - 1), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        if !item.strokes.isEmpty {
                            Image(systemName: "pencil")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    if item.text.isEmpty {
                        Text("Drawing").font(.subheadline).italic().foregroundStyle(.secondary)
                    } else {
                        Text(item.text).font(.subheadline).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isReferenced ? Color.cyan.opacity(0.12) : Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(border, lineWidth: 1.5))
            .opacity(isDisabled ? 0.45 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .accessibilityLabel("\(session.isReferencing ? "Reference" : "Edit") item \(number), \(title)")
        .accessibilityValue(item.text)
    }
}

/// A row that a swipe to the left removes, as in Mail: a short swipe uncovers a remove button,
/// and a long one removes the row at once. It is not a `List`, whose swipe actions this would
/// otherwise use, because a `List` cannot size itself to a few rows under the field.
private struct SwipeToRemove<Content: View>: View {
    let tap: () -> Void
    let remove: () -> Void
    @ViewBuilder let content: Content
    /// Where the row rests: 0, or open on the remove button.
    @State private var rest: CGFloat = 0
    @State private var removing = false
    @GestureState private var drag: CGFloat?
    @State private var width: CGFloat = 0
    private let button: CGFloat = 76

    var body: some View {
        let offset = removing ? -width : min(rest + (drag ?? 0), 0)
        content
            .overlay {
                // While open, a tap on the row closes it instead of selecting the item.
                if rest != 0 {
                    Color.clear.contentShape(Rectangle()).onTapGesture { withAnimation(.snappy) { rest = 0 } }
                }
            }
            .offset(x: offset)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .background(alignment: .trailing) {
                if offset < 0 {
                    Button("Remove", systemImage: "trash", role: .destructive, action: removeNow)
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: max(-offset, button), alignment: .center)
                        .frame(maxHeight: .infinity)
                        .background(.red, in: RoundedRectangle(cornerRadius: 12))
                        .buttonStyle(.plain)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture(perform: tap)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .updating($drag) { value, state, _ in
                        guard state != nil || abs(value.translation.width) > abs(value.translation.height) else { return }
                        state = value.translation.width
                    }
                    .onEnded { value in
                        guard abs(value.translation.width) > abs(value.translation.height) || rest != 0 else { return }
                        let end = rest + value.predictedEndTranslation.width
                        if end < -width * 0.6 { removeNow() } else {
                            withAnimation(.snappy) { rest = end < -button / 2 ? -button : 0 }
                        }
                    }
            )
            .animation(.snappy, value: drag == nil)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, tap)
            .accessibilityAction(named: "Remove", removeNow)
    }

    private func removeNow() {
        withAnimation(.snappy) { removing = true } completion: {
            remove()
        }
    }
}

/// The target between its parent and its child on the picked path. Stepping to either moves the
/// target, and the neighbors follow.
private struct Chain: View {
    let session: Session
    @State private var showsInfo = false

    var body: some View {
        let path = session.path
        let level = min(session.level, path.count - 1)
        HStack(spacing: 8) {
            neighbor(level + 1 < path.count ? path[level + 1] : nil, isParent: true) { session.step(to: level + 1) }
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                Button { showsInfo = true } label: {
                    Text(session.target.title)
                        .font(.headline)
                        .foregroundStyle(.yellow)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows its source and data")
                .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                    TargetInfo(session: session)
                        .presentationCompactAdaptation(.popover)
                        .presentationBackground(Color(white: 0.17))
                }
                Button("Deselect component", systemImage: "xmark.circle.fill") {
                    showsInfo = false
                    session.select(0)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle().inset(by: -6))
            }
            .layoutPriority(1)
            neighbor(level > 0 ? path[level - 1] : nil, isParent: false) { session.step(to: level - 1) }
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func neighbor(_ node: Node?, isParent: Bool, action: @escaping () -> Void) -> some View {
        if let node {
            Button(action: action) {
                HStack(spacing: 3) {
                    if isParent { Image(systemName: "chevron.left").font(.caption2.bold()) }
                    Text(node.name).lineLimit(1)
                    if !isParent { Image(systemName: "chevron.right").font(.caption2.bold()) }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(white: 0.2), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Select \(isParent ? "parent" : "child"), \(node.title)")
        } else {
            Color.clear.frame(height: 1)
        }
    }
}

/// The target's code location, how many sibling parts match it, and its data, kept out of the
/// panel so the field has the room.
private struct TargetInfo: View {
    let session: Session

    var body: some View {
        let target = session.target
        let component = session.capture.nearestComponent(from: target.id)
        let data = target.data ?? component?.data
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if component?.source != nil || !session.similar.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        if let source = component?.source {
                            Text(source.description)
                        }
                        Spacer(minLength: 0)
                        if !session.similar.isEmpty {
                            Text("\(session.similar.count) similar").foregroundStyle(.yellow.opacity(0.7))
                        }
                    }
                    .font(.caption.monospaced())
                }
                if let data {
                    Text(data).font(.caption2.monospaced())
                }
                if component?.source == nil && session.similar.isEmpty && data == nil {
                    Text("No source or data").font(.caption)
                }
            }
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: 360, maxHeight: 320)
        .fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(...EditorView.largestTextSize)
    }
}

private extension ShareTarget {
    @ViewBuilder var label: some View {
        if let image {
            Label { Text(title) } icon: { image }
        } else {
            Label(title, systemImage: systemImage)
        }
    }
}

private struct ShareMenu: View {
    let share: (ShareTarget) -> Void
    let newWebhook: () -> Void

    var body: some View {
        Menu {
            ForEach(ShareTarget.available, id: \.self) { target in
                Button {
                    share(target)
                } label: {
                    target.label
                }
            }
            Section {
                Button("New Webhook", systemImage: "plus", action: newWebhook)
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
    }
}

enum Palette {
    /// The web package's `palette`, in the same order.
    static let colors: [UIColor] = [0xE6194B, 0x1F6FEB, 0x2E9E44, 0xF58231, 0x8E44D9, 0x0EA5B7, 0xE040B0, 0x8B5A2B, 0x307060, 0x9AB500, 0xD4A000, 0x6B7280].map { hex in
        UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func uiColor(_ index: Int) -> UIColor { colors[index % colors.count] }
    static func color(_ index: Int) -> Color { Color(uiColor: uiColor(index)) }
}
#endif
