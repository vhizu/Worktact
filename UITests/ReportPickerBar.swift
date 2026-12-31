import Foundation

/// Pure geometry for the native export sheet. No locations or document names.
struct ReportPickerBar {
    let visible: CGRect
    private let panel: CGRect
    private let screen: CGRect
    private let save: CGRect

    static func stable(_ a: CGRect, _ b: CGRect) -> Bool {
        guard valid(a), valid(b), a.intersects(b) else { return false }
        return abs(a.minX - b.minX) <= 1 && abs(a.maxX - b.maxX) <= 1
            && abs(a.minY - b.minY) <= 1 && abs(a.maxY - b.maxY) <= 1
    }

    private static func valid(_ rect: CGRect) -> Bool {
        !rect.isInfinite && !rect.isNull
            && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
            && rect.size.width > 0 && rect.size.height > 0
    }

    init?(panel: CGRect, screen: CGRect, save: CGRect) {
        guard Self.valid(panel), Self.valid(screen), Self.valid(save),
              panel.width / screen.width <= 2, panel.height / screen.height <= 2 else { return nil }
        let visible = panel.intersection(screen)
        guard Self.valid(visible), visible.height >= 22,
              visible.midY < screen.midY, screen.contains(save),
              visible.contains(CGPoint(x: save.midX, y: save.midY)) else { return nil }
        self.visible = visible
        self.panel = panel
        self.screen = screen
        self.save = save
    }

    func permitsCancel(_ frame: CGRect) -> Bool {
        // A similarly named folder menu in the title is not a command.
        let leadingEdge = visible.minX + visible.width * 0.32
        let trailingEdge = visible.maxX - visible.width * 0.32
        let opposite = (frame.midX < leadingEdge && save.midX > trailingEdge)
            || (frame.midX > trailingEdge && save.midX < leadingEdge)
        return Self.valid(frame) && opposite && screen.contains(frame)
            && visible.contains(CGPoint(x: frame.midX, y: frame.midY))
            && !frame.intersects(save)
    }

    struct Pull {
        let x: CGFloat
        let y: CGFloat
        let distance: CGFloat
    }

    /// Intersect the whole bar with the display first. A cropped bar can
    /// have a usable middle strip even if it has no default tap point.
    /// Exclude every command plus clearance before selecting a grip.
    func pull(avoiding controls: [CGRect]) -> Pull? {
        guard controls.allSatisfy(Self.valid) else { return nil }
        let y = visible.midY
        let left = visible.minX + 12
        let right = visible.maxX - 12
        let blocked = ([save] + controls).map { $0.insetBy(dx: -12, dy: -12) }
            .filter { $0.minY <= y && y <= $0.maxY && $0.maxX >= left && $0.minX <= right }
            .sorted { $0.minX < $1.minX }
        var edge = left
        var widest: CGFloat = 0
        var grip = left
        for zone in blocked {
            if zone.minX - edge > widest {
                widest = zone.minX - edge
                grip = edge + widest / 2
            }
            edge = max(edge, zone.maxX)
        }
        if right - edge > widest {
            widest = right - edge
            grip = edge + widest / 2
        }
        guard widest >= 12, visible.contains(CGPoint(x: grip, y: y)) else { return nil }
        // XCUIElement normalizes against the actual panel, not its intersection.
        let pull = Pull(x: (grip - panel.minX) / panel.width,
                        y: (y - panel.minY) / panel.height,
                        distance: (screen.maxY - y) * 0.78)
        let start = CGPoint(x: panel.minX + panel.width * pull.x,
                            y: panel.minY + panel.height * pull.y)
        let end = CGPoint(x: start.x, y: start.y + pull.distance)
        guard (0...1).contains(pull.x), (0...1).contains(pull.y),
              abs(start.x - grip) < 0.1, abs(start.y - y) < 0.1,
              visible.contains(start), screen.contains(end), end.y > screen.midY,
              !([save] + controls).contains(where: { $0.insetBy(dx: -11, dy: -11).contains(start) })
        else { return nil }
        return pull
    }
}
