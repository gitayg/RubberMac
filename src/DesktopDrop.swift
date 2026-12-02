import CoreGraphics

// The desktop bar as the place to drop a Dock icon, to move that app's windows to another desktop. DesktopBar is the
// target and sets DesktopDrop.target when it starts; DockIconDrag uses it while a drag is under way.
protocol DesktopDropTarget: AnyObject {
    // Brings the bar up by the Dock and keeps it up, whatever the Dock does, until endDrop. False when it can't be shown
    // (turned off, or no Dock at the bottom).
    func beginDrop() -> Bool
    // The Space of the chip under a point in global CGEvent coordinates (top-left origin), nil when not over one.
    func dropSpace(at point: CGPoint) -> UInt64?
    // Marks that chip as where a drop would go; nil marks none.
    func markDrop(_ space: UInt64?)
    // The bar comes and goes with the Dock again.
    func endDrop()
}

enum DesktopDrop {
    static weak var target: DesktopDropTarget?
}
