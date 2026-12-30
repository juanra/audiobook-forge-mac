import AppKit

/// A progress bar over the Dock icon.
final class DockProgress {
    private let bar = NSProgressIndicator()
    private lazy var view: NSImageView = {
        let tile = NSApp.dockTile
        let icon = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        bar.style = .bar
        bar.isIndeterminate = false
        bar.maxValue = 1
        bar.frame = NSRect(x: 12, y: 8, width: tile.size.width - 24, height: 16)
        icon.addSubview(bar)
        return icon
    }()

    func show(_ fraction: Double?) {
        let tile = NSApp.dockTile
        guard let fraction else {
            guard tile.contentView != nil else { return }
            tile.contentView = nil
            tile.display()
            return
        }
        if tile.contentView == nil {
            // Asked every time: the icon follows the style chosen in System Settings.
            view.image = NSApp.applicationIconImage
            tile.contentView = view
        }
        bar.doubleValue = fraction
        tile.display()
    }
}
