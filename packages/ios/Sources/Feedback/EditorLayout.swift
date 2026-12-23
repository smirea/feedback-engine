import CoreGraphics

/// Lays the editor out so the picture is as large as the window allows and little is left empty
/// around it. A capture has its window's shape, so a column beside it always leaves room under it,
/// which the field fills. The web package's `editorLayout` follows the same rules.
struct EditorLayout: Equatable {
    /// Whether the items sit in a column beside the picture, instead of under the field.
    var columns: Bool
    /// Whether the field sits under the picture. Without room there, it goes into the column.
    var fieldUnder: Bool
    /// The column's width.
    var side: CGFloat
    /// The scale that shows the whole part of the capture that was on screen.
    var scale: CGFloat

    /// `window` is the room under the navigation bar, without a keyboard. `field` and `toggle` are
    /// the heights of the field with its chain and of the button that opens the list.
    init(window: CGSize, capture: CGSize, field: CGFloat, toggle: CGFloat) {
        func fit(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
            min(1, (width - 24) / capture.width, (height - 16) / capture.height)
        }
        let narrowest = min(max((window.width * 0.28).rounded(), 250), 340)
        let beside = window.width - narrowest
        let stacked = fit(window.width, window.height - field - toggle)
        let alone = fit(beside, window.height)
        let above = fit(beside, window.height - field)
        // A column shows every item at once, which is worth a slightly smaller picture.
        columns = window.width >= 600 && alone >= stacked * 0.85
        fieldUnder = columns && above >= alone * 0.9
        let best = columns ? (fieldUnder ? above : alone) : stacked
        // Below half the width, targets get too small to tap, so the picture scrolls instead.
        let pane = columns ? beside : window.width
        scale = max(best, min(1, (pane - 24) / capture.width) / 2, 0.05)
        // A capture taller than the window leaves room at its sides, which the column takes up to a
        // readable width.
        side = max(narrowest, min((window.width - 24 - capture.width * scale).rounded(.down), 400))
    }
}
