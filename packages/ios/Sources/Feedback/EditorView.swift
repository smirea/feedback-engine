#if canImport(UIKit)
import SwiftUI
import UIKit

struct EditorView: View {
    /// Past this size the header wraps and the panel leaves no room for the screenshot.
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
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                header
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
            }
            .ignoresSafeArea(.keyboard)
            TargetPanel(session: session, composing: $composing, maxFieldHeight: height * 0.6)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    if panelHeight == 0 { panelHeight = $0.height }
                    panelTop = $0.minY
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .background(Color(white: 0.08).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...EditorView.largestTextSize)
        .alert("Discard feedback?", isPresented: $confirmsClose) {
            Button("Discard", role: .destructive, action: dismiss)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            let count = session.unshared.count
            Text(count == 0 ? "Closing discards the feedback you're typing." : "Closing discards \(Self.items(count)) you haven't shared.")
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button("Close", systemImage: "xmark") {
                if session.isTyping || !session.unshared.isEmpty { confirmsClose = true } else { dismiss() }
            }
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
            Spacer()
            Text("Feedback").font(.headline).lineLimit(1).minimumScaleFactor(0.6)
            Spacer()
            ShareMenu(share: share, newWebhook: newWebhook)
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .disabled(session.items.isEmpty)
            ForEach(ShareTarget.pinned, id: \.self) { target in
                Button {
                    composing = false
                    share(target)
                } label: {
                    if let image = target.image {
                        image.resizable().scaledToFit().frame(width: 30, height: 30)
                    } else {
                        Image(systemName: target.systemImage)
                    }
                }
                .frame(width: 44, height: 44)
                .accessibilityLabel(target.title)
                .disabled(session.items.isEmpty)
            }
        }
        .font(.title2.weight(.medium))
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            let capture = session.capture
            let widthFit = (proxy.size.width - 24) / capture.screen.width
            // Smaller than half the width, the screenshot is too small to tap. It scrolls behind
            // the panel instead.
            let scale = max(min(widthFit, (proxy.size.height - panelHeight - 16) / capture.visible.height), widthFit / 2, 0.05)
            let size = CGSize(width: capture.screen.width * scale, height: capture.screen.height * scale)
            let bottom = max(proxy.frame(in: .global).maxY - panelTop, panelHeight) + 8
            ZoomableScroll(
                contentSize: size, top: 8, bottom: bottom, initialOffset: capture.visible.minY * scale, zoom: zoom,
                content: canvas(size: size, scale: scale).dynamicTypeSize(dynamicTypeSize)
            )
        }
    }

    private func canvas(size: CGSize, scale: CGFloat) -> some View {
        let capture = session.capture
        let target = session.target
        let zoom = zoom.scale
        return ZStack(alignment: .topLeading) {
            Image(decorative: capture.image, scale: capture.scale)
                .resizable()
                .frame(width: size.width, height: size.height)
            ForEach(session.similar, id: \.self) { id in
                Box(frame: capture.nodes[id].frame, scale: scale, zoom: zoom, color: .yellow.opacity(0.5), lineWidth: 1, fill: .yellow.opacity(0.08))
            }
            ForEach(session.items) { item in
                Box(frame: capture.nodes[item.target].frame, scale: scale, zoom: zoom, color: Palette.color(session.colorIndex(of: item.target)), number: session.annotations.number(of: item.target))
            }
            ForEach(session.visibleReferences, id: \.self) { reference in
                Box(frame: capture.nodes[reference.target].frame, scale: scale, zoom: zoom, color: Palette.color(session.colorIndex(of: reference.target)), tag: reference.tag)
            }
            if target.kind != .screen {
                Box(frame: target.frame, scale: scale, zoom: zoom, color: .yellow, lineWidth: 2)
            }
            if let reference = session.referenceTarget {
                Box(frame: reference.frame, scale: scale, zoom: zoom, color: .cyan, lineWidth: 2, fill: .cyan.opacity(0.12))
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
        .accessibilityHint("Tap a component to give it feedback. Pinch to zoom.")
        .accessibilityAddTraits(.allowsDirectInteraction)
    }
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
    let content: Content

    func makeCoordinator() -> Coordinator { Coordinator(host: UIHostingController(rootView: content), zoom: zoom) }

    func makeUIView(context: Context) -> CanvasScrollView {
        let scroll = CanvasScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.keyboardDismissMode = .none
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.backgroundColor = .clear
        scroll.pendingOffset = initialOffset
        let host = context.coordinator.host
        host.view.backgroundColor = .clear
        host.sizingOptions = []
        scroll.addSubview(host.view)
        scroll.canvas = host.view
        return scroll
    }

    func updateUIView(_ scroll: CanvasScrollView, context: Context) {
        let host = context.coordinator.host
        host.rootView = content
        if scroll.baseSize != contentSize {
            let zoom = scroll.zoomScale
            scroll.zoomScale = 1
            host.view.frame = CGRect(origin: .zero, size: contentSize)
            scroll.contentSize = contentSize
            scroll.baseSize = contentSize
            scroll.zoomScale = zoom
        }
        scroll.margins = (top, bottom)
        scroll.setNeedsLayout()
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        let host: UIHostingController<Content>
        let zoom: ZoomLevel

        init(host: UIHostingController<Content>, zoom: ZoomLevel) {
            self.host = host
            self.zoom = zoom
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host.view }

        func scrollViewDidZoom(_ scrollView: UIScrollView) { scrollView.setNeedsLayout() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            zoom.scale = scale
        }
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

private struct Box: View {
    let frame: CGRect
    let scale: CGFloat
    var zoom: CGFloat = 1
    let color: Color
    var number: Int?
    var tag: String?
    var lineWidth: CGFloat = 1.5
    var fill: Color = .clear

    var body: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(fill)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth / zoom, dash: [4 / zoom, 3 / zoom]))
            .frame(width: max(frame.width * scale, 4), height: max(frame.height * scale, 4))
            .overlay(alignment: .topLeading) {
                if let number {
                    Text("\(number)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(color, in: Circle())
                        .scaleEffect(1 / zoom, anchor: .topLeading)
                        .offset(x: -6 / zoom, y: -6 / zoom)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let tag {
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
            }
            .offset(x: frame.minX * scale, y: frame.minY * scale)
            .allowsHitTesting(false)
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
                Text("Tap the screenshot to pick a component.").font(.subheadline).foregroundStyle(.secondary)
            }
            if session.isReferencing {
                ReferencePicker(session: session)
            }
            HStack(alignment: .bottom, spacing: 8) {
                if let editing = session.editing {
                    let number = session.annotations.number(of: editing.target)
                    Text("\(number)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Palette.color(session.colorIndex(of: editing.target)), in: Circle())
                        .padding(.bottom, 8)
                        .accessibilityLabel("Editing item \(number)")
                }
                HStack(alignment: .bottom, spacing: 6) {
                    TextField("Feedback on \(target.name)…", text: $session.text, axis: .vertical)
                        .lineLimit(1...max(Int((maxFieldHeight - 16) / lineHeight), 1))
                        .focused(composing)
                        .accessibilityLabel("Feedback text")
                    if let editing = session.editing {
                        clear("Remove item \(session.annotations.number(of: editing.target))")
                    } else if !session.text.isEmpty {
                        clear("Clear feedback")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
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

/// Shown while the text ends in `@`: a hint until a tap picks a node, then that node with buttons to
/// move up or down its path and to insert it.
private struct ReferencePicker: View {
    let session: Session

    var body: some View {
        HStack(spacing: 8) {
            if let node = session.referenceTarget {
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
                Label(session.items.isEmpty ? "Tap an element to reference it" : "Tap an element or an item to reference it", systemImage: "at")
                    .font(.subheadline)
                    .foregroundStyle(.cyan)
                Spacer(minLength: 0)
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
        let number = session.annotations.number(of: item.target)
        let title = session.capture.nodes[item.target].title
        let isReferenced = item.target == session.referenceTarget?.id
        let border: Color = isReferenced ? .cyan : item.id == session.editing?.id ? .yellow : .clear
        return SwipeToRemove {
            if session.isReferencing { session.pickReference(item.target) } else { session.select(item.target) }
        } remove: {
            session.remove(item.id)
        } content: {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Palette.color(session.colorIndex(of: item.target)), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                    Text(item.text).font(.subheadline).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isReferenced ? Color.cyan.opacity(0.12) : Color(white: 0.17), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(border, lineWidth: 1.5))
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
            Button { showsInfo = true } label: {
                Text(session.target.title)
                    .font(.headline)
                    .foregroundStyle(.yellow)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Shows its source and data")
            .layoutPriority(1)
            .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                TargetInfo(session: session)
                    .presentationCompactAdaptation(.popover)
                    .presentationBackground(Color(white: 0.17))
            }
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

private struct ShareMenu: View {
    let share: (ShareTarget) -> Void
    let newWebhook: () -> Void

    var body: some View {
        Menu {
            ForEach(ShareTarget.available, id: \.self) { target in
                Button {
                    share(target)
                } label: {
                    if let image = target.image {
                        Label { Text(target.title) } icon: { image }
                    } else {
                        Label(target.title, systemImage: target.systemImage)
                    }
                }
            }
            Section {
                Button("New Webhook", systemImage: "plus", action: newWebhook)
            }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .menuStyle(.button)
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
