// Keep post-capture actions nearby without taking focus from the destination app.
import AppKit
import ClipStageKit

@MainActor package final class CaptureNotice: NSPanel {
    package init() {
        super.init(
            contentRect: .init(x: 0, y: 0, width: 450, height: 54), styleMask: .nonactivatingPanel,
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hidesOnDeactivate = false
    }
    var dismissal: Task<Void, Never>?
    package func present(_ payload: ClipPayload, stage: StageWindow?, copied: Bool) {
        dismissal?.cancel()
        let root = surface(10)
        contentView = root
        let message = [L(copied ? "已复制" : "已保存"), stage != nil ? L("已钉为对比层") : nil].compactMap { $0 }.joined(
            separator: " · ")
        let label = NSTextField(labelWithString: message)
        let buttons = stack([
            label,
            Button("仅复制") { [weak self, weak stage] in
                if PasteboardWriter.write(payload.assets) {
                    stage?.close()
                    self?.orderOut(nil)
                }
            },
            Button("关闭对比层") { [weak self, weak stage] in
                stage?.close()
                self?.orderOut(nil)
            },
        ])
        if stage == nil, let close = buttons.arrangedSubviews.last { buttons.removeArrangedSubview(close); close.removeFromSuperview() }
        buttons.frame = root.bounds.insetBy(dx: 12, dy: 8)
        root.addSubview(buttons)
        if let screen = cursorScreen() {
            setFrameOrigin(.init(x: screen.visibleFrame.maxX - frame.width - 18, y: screen.visibleFrame.minY + 18))
        }
        orderFrontRegardless()
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
        dismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.orderOut(nil)
            self?.contentView = nil
        }
    }
}
