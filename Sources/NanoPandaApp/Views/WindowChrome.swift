import AppKit
import SwiftUI

/// 让红绿灯与 52pt 高的顶栏垂直居中。
///
/// 系统把红绿灯放在 28pt 高的标题栏里（中心距窗口顶部 14pt），而这个应用的侧栏顶行和头部都是 52pt 高，
/// 红绿灯应与它们的图标行对齐。做法是把标题栏容器撑高到同样的高度，AppKit 会把红绿灯在容器里垂直居中。
///
/// 窗口缩放、全屏切换、换屏之后 AppKit 会重置容器，所以每次都重新应用；
/// 全屏下标题栏由系统接管，不做调整。万一系统结构变化导致找不到容器，什么也不做——红绿灯只是回到默认位置。
struct WindowChromeAligner: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> AlignerView { AlignerView(height: height) }

    func updateNSView(_ view: AlignerView, context: Context) {
        view.height = height
        view.apply()
    }

    final class AlignerView: NSView {
        var height: CGFloat
        private var observers: [NSObjectProtocol] = []

        init(height: CGFloat) {
            self.height = height
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // 缩放时 AppKit 会反复重置容器，每次通知都立即对齐。
            let layoutChanges: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification,
            ]
            // 全屏进出和换屏时，系统恢复标题栏的时机可能晚于通知，稍后再对齐一次。
            let transitions: [Notification.Name] = [
                NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification,
            ]
            observers = layoutChanges.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                }
            } + transitions.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.apply()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.apply() }
                    }
                }
            }
            apply()
            // 窗口刚创建时标题栏还没完成布局，下一轮再对齐一次。
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let titlebar = close.superview,
                  let container = titlebar.superview,
                  let frameView = container.superview else { return }
            let target = NSRect(x: 0, y: frameView.bounds.height - height, width: frameView.bounds.width, height: height)
            if container.frame != target { container.frame = target }
            if titlebar.frame != container.bounds { titlebar.frame = container.bounds }
            // 红绿灯在标题栏里垂直居中。
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                guard let button = window.standardWindowButton(kind) else { continue }
                let y = (titlebar.bounds.height - button.frame.height) / 2
                if button.frame.origin.y != y { button.setFrameOrigin(NSPoint(x: button.frame.origin.x, y: y)) }
            }
        }
    }
}
