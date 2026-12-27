import AppKit

/// The small window shown while an update downloads and installs: one line of text above a bar.
/// Cordon has no other window, so this is where the progress is seen. It stays above the other
/// windows and goes away by itself: with the old version when the new one opens, or before the
/// alert that says why the update was not installed.
@MainActor
final class UpdateProgress {
    private let label = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var window: NSPanel?

    /// `fraction`: how much of the download has arrived, from 0 to 1, or nil when there is no telling.
    func show(_ text: String, fraction: Double?) {
        let window = window ?? makeWindow()
        self.window = window
        label.stringValue = text
        if let fraction {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
            bar.doubleValue = min(max(fraction, 0), 1)
        } else {
            bar.isIndeterminate = true
            bar.startAnimation(nil)
        }
        if !window.isVisible {
            window.center()
            window.orderFrontRegardless()
        }
    }

    func close() {
        bar.stopAnimation(nil)
        window?.orderOut(nil)
    }

    private func makeWindow() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = "Updating Cordon"
        panel.isReleasedWhenClosed = false
        // A menu bar app is rarely the active one: the window must not hide when another app is.
        panel.hidesOnDeactivate = false
        panel.level = .floating

        label.lineBreakMode = .byTruncatingTail
        bar.style = .bar
        bar.minValue = 0
        bar.maxValue = 1

        let stack = NSStackView(views: [label, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Tokens.Space.s
        stack.edgeInsets = NSEdgeInsets(top: Tokens.Space.l, left: Tokens.Space.l, bottom: Tokens.Space.l, right: Tokens.Space.l)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: Tokens.Size.updateWindowWidth),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -2 * Tokens.Space.l),
            label.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -2 * Tokens.Space.l),
        ])
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        return panel
    }
}
