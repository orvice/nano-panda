import AppKit
import NanoPandaCore
import SwiftUI

// MARK: 设计令牌

/// 间距刻度：4 / 8 / 12 / 16 / 24 / 32。
enum Gap {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

/// 圆角刻度：6 / 8 / 10 / 12。
enum Corner {
    static let sm: CGFloat = 6
    static let base: CGFloat = 8
    static let md: CGFloat = 10
    static let lg: CGFloat = 12
}

enum WorkspaceStyle {
    static let ink = color(0x111827)
    static let secondary = color(0x4B5563)
    static let muted = color(0x6B7280)
    static let sidebar = color(0xF7F8FA)
    static let neutral = color(0xF3F4F6)
    static let inset = color(0xF9FAFB)
    static let border = color(0xE5E7EB)
    static let strongBorder = color(0xD1D5DB)
    static let blue = color(0x2563EB)
    static let blueTint = color(0xEFF6FF)
    static let blueBorder = color(0xBFDBFE)
    static let green = color(0x10B981)
    static let greenTint = color(0xECFDF5)
    static let greenInk = color(0x005236)
    static let amber = color(0xF59E0B)
    static let amberTint = color(0xFFEEDE)
    static let amberInk = color(0x653E00)
    static let red = color(0xBA1A1A)
    static let redTint = color(0xFFEDEA)

    static let headline = Font.system(size: 22, weight: .semibold)
    static let section = Font.system(size: 16, weight: .semibold)
    static let title = Font.system(size: 14, weight: .semibold)
    static let body = Font.system(size: 13)
    static let label = Font.system(size: 13, weight: .medium)
    static let small = Font.system(size: 12)
    static let smallLabel = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 12, weight: .semibold)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let monoLabel = Font.system(size: 12, weight: .medium, design: .monospaced)

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static func dot(_ status: SyncStatus) -> Color {
        switch status {
        case .synced: return green
        case .pending, .drift: return amber
        case .unavailable: return red
        case .missing, .unmanaged: return strongBorder
        }
    }

    static func tone(_ status: SyncStatus) -> (fill: Color, ink: Color) {
        switch status {
        case .synced: return (greenTint, greenInk)
        case .pending, .drift: return (amberTint, amberInk)
        case .unavailable: return (redTint, red)
        case .missing, .unmanaged: return (neutral, secondary)
        }
    }
}

extension AssignmentState {
    var dot: Color {
        switch self {
        case .synced: return WorkspaceStyle.green
        case .pending, .drift: return WorkspaceStyle.amber
        case .unavailable: return WorkspaceStyle.red
        case .disabled: return WorkspaceStyle.strongBorder
        }
    }

    /// 工具分布图中方块的底色、边框和文字颜色。
    var tile: (fill: Color, stroke: Color, ink: Color) {
        switch self {
        case .synced: return (WorkspaceStyle.greenTint, WorkspaceStyle.green.opacity(0.3), WorkspaceStyle.greenInk)
        case .pending, .drift: return (WorkspaceStyle.amberTint, WorkspaceStyle.amber.opacity(0.3), WorkspaceStyle.amberInk)
        case .unavailable: return (WorkspaceStyle.redTint, WorkspaceStyle.red.opacity(0.3), WorkspaceStyle.red)
        case .disabled: return (WorkspaceStyle.inset, WorkspaceStyle.border, WorkspaceStyle.muted)
        }
    }
}

extension ServerOverview.Health {
    var dot: Color {
        switch self {
        case .idle: return WorkspaceStyle.strongBorder
        case .synced: return WorkspaceStyle.green
        case .pending: return WorkspaceStyle.amber
        case .error: return WorkspaceStyle.red
        }
    }

    var label: String {
        switch self {
        case .idle: return "未启用"
        case .synced: return "已同步"
        case .pending: return "待同步"
        case .error: return "需要检查"
        }
    }
}

// MARK: 按钮与控件

struct WorkspaceButton: ButtonStyle {
    enum Kind { case normal, primary, quiet, danger }
    var kind = Kind.normal
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(minHeight: 32)
            .foregroundStyle(kind == .primary ? .white : kind == .danger ? WorkspaceStyle.red : WorkspaceStyle.ink)
            .background(kind == .primary ? WorkspaceStyle.blue : kind == .quiet ? .clear : .white, in: RoundedRectangle(cornerRadius: Corner.sm))
            .overlay {
                RoundedRectangle(cornerRadius: Corner.sm)
                    .strokeBorder(kind == .primary || kind == .quiet ? .clear : WorkspaceStyle.border)
            }
            .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// 悬停或选中时显示浅灰底色，用于侧栏行和图标按钮。
struct HoverHighlight: ViewModifier {
    var selected = false
    var cornerRadius = Corner.base
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(selected || hovering ? WorkspaceStyle.neutral : .clear, in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .onHover { hovering = $0 }
    }
}

/// 28pt 方形图标按钮，悬停时出现灰底。
struct IconButton: View {
    let symbol: String
    let label: String
    var tint = WorkspaceStyle.muted
    var active = false
    var badge = false
    /// 角标外圈的颜色，应与按钮所在背景一致（侧栏灰或白）。
    var badgeRing = WorkspaceStyle.sidebar
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? WorkspaceStyle.blue : tint)
                .opacity(enabled ? 1 : 0.35)
                .frame(width: 28, height: 28)
                .overlay(alignment: .topTrailing) {
                    if badge {
                        Circle().fill(WorkspaceStyle.amber)
                            .frame(width: 7, height: 7)
                            .overlay { Circle().strokeBorder(badgeRing, lineWidth: 1.5) }
                            .offset(x: -4, y: 4)
                    }
                }
                .hoverHighlight(cornerRadius: Corner.sm)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 8

    var body: some View {
        Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct WorkspaceSegments<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    var equalWidth = false
    let title: (Option) -> String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 25)
                        .frame(maxWidth: equalWidth ? .infinity : nil)
                        .foregroundStyle(option == selection ? WorkspaceStyle.blue : WorkspaceStyle.secondary)
                        .background(option == selection ? .white : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(option == selection ? WorkspaceStyle.border : .clear) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(3)
        .background(WorkspaceStyle.neutral, in: RoundedRectangle(cornerRadius: Corner.base))
        .overlay { RoundedRectangle(cornerRadius: Corner.base).strokeBorder(WorkspaceStyle.border) }
    }
}

/// 悬浮在内容底部的胶囊标签栏。
struct PillTabs<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    var flagged: (Option) -> Bool = { _ in false }

    var body: some View {
        HStack(spacing: Gap.xs) {
            ForEach(options, id: \.self) { option in
                Button {
                    selection = option
                } label: {
                    HStack(spacing: 5) {
                        Text(title(option))
                        if flagged(option) { StatusDot(color: WorkspaceStyle.amber, size: 6) }
                    }
                    .font(WorkspaceStyle.smallLabel)
                    .foregroundStyle(option == selection ? WorkspaceStyle.ink : WorkspaceStyle.secondary)
                    .padding(.horizontal, Gap.md).padding(.vertical, Gap.xs + 1)
                    .background(option == selection ? WorkspaceStyle.neutral : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option == selection ? .isSelected : [])
            }
        }
        .padding(Gap.xs)
        .workspaceSurface(Capsule(), shadow: .large)
    }
}

struct FormatBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(WorkspaceStyle.secondary)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.white, in: RoundedRectangle(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(WorkspaceStyle.border) }
            .fixedSize()
    }
}

struct WorkspaceStatus: View {
    let status: SyncStatus
    var filled = true

    var body: some View {
        let tone = WorkspaceStyle.tone(status)
        HStack(spacing: 5) {
            Circle().fill(WorkspaceStyle.dot(status)).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(status.rawValue).font(.system(size: 11, weight: .medium))
        }
        .fixedSize()
        .padding(.horizontal, filled ? 7 : 0).padding(.vertical, 3)
        .foregroundStyle(filled ? tone.ink : WorkspaceStyle.secondary)
        .background(filled ? tone.fill : .clear, in: Capsule())
    }
}

// MARK: 卡片与数据组件

enum WorkspaceShadow { case small, large }

extension View {
    func workspaceCard(padding: CGFloat = Gap.lg) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: Corner.lg))
            .overlay { RoundedRectangle(cornerRadius: Corner.lg).strokeBorder(WorkspaceStyle.border) }
    }

    func workspaceField() -> some View {
        self.font(WorkspaceStyle.mono)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.sm))
            .overlay { RoundedRectangle(cornerRadius: Corner.sm).strokeBorder(WorkspaceStyle.border) }
    }

    /// 与设计稿的 shadow-sm / shadow-lg 对应的两档阴影。
    ///
    /// 只能加在底板形状上（见 `workspaceSurface`）：直接加在整个容器上时，
    /// SwiftUI 会让容器里每个带填充的子视图各自投影，卡片里的小块和按钮会出现多余的影子。
    @ViewBuilder
    func workspaceShadow(_ level: WorkspaceShadow) -> some View {
        switch level {
        case .small:
            shadow(color: .black.opacity(0.05), radius: 1, x: 0, y: 1)
        case .large:
            shadow(color: .black.opacity(0.10), radius: 7, x: 0, y: 8)
                .shadow(color: .black.opacity(0.08), radius: 3, x: 0, y: 3)
        }
    }

    /// 带描边的底板：白底（或指定颜色）+ 1pt 边框，可选阴影。阴影只画在底板上，不会波及内容。
    func workspaceSurface<S: InsettableShape>(
        _ shape: S, fill: Color = .white, shadow level: WorkspaceShadow? = nil
    ) -> some View {
        background {
            if let level {
                shape.fill(fill).workspaceShadow(level)
            } else {
                shape.fill(fill)
            }
        }
        .overlay { shape.strokeBorder(WorkspaceStyle.border) }
    }

    func hoverHighlight(selected: Bool = false, cornerRadius: CGFloat = Corner.base) -> some View {
        modifier(HoverHighlight(selected: selected, cornerRadius: cornerRadius))
    }
}

/// 自动换行的横向排布，用于芯片和标签：放不下时折到下一行，而不是被裁掉或要求横向滚动。
struct FlowLayout: Layout {
    var spacing: CGFloat = Gap.xs
    var lineSpacing: CGFloat = Gap.xs

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let limit = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > limit {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width
            widest = max(widest, x)
            x += spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 卡片标题行：图标 + 标题，右侧可放说明文字或操作。
struct CardHeader<Trailing: View>: View {
    let symbol: String
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Gap.sm) {
            HStack(spacing: Gap.xs + 2) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(WorkspaceStyle.muted)
                    .accessibilityHidden(true)
                Text(title).font(WorkspaceStyle.title).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: Gap.sm)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(symbol: String, title: String) {
        self.init(symbol: symbol, title: title) { EmptyView() }
    }
}

/// 一个带进度条的指标：说明、数值、进度。
struct MetricBar: View {
    let label: String
    let value: String
    let fraction: Double
    var tint = WorkspaceStyle.blue

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
            Text(value).font(WorkspaceStyle.section).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(WorkspaceStyle.neutral)
                    Capsule().fill(tint).frame(width: max(0, min(1, fraction)) * proxy.size.width)
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 检查器里的左右对齐键值行。
struct KeyValueRow: View {
    let label: String
    let value: String
    var mono = true
    var tint = WorkspaceStyle.ink

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            // 变量名可能很长（如 GITHUB_PERSONAL_ACCESS_TOKEN）：先略微缩小，仍放不下才中间截断，保持一行。
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted)
                .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.middle)
                .help(label)
            Spacer(minLength: Gap.md)
            Text(value)
                .font(mono ? WorkspaceStyle.monoLabel : WorkspaceStyle.smallLabel)
                .foregroundStyle(tint)
                .lineLimit(1).truncationMode(.middle)
                .layoutPriority(1)
                .textSelection(.enabled)
        }
    }
}

/// 检查器顶部的三格指标。
struct StatTile: View {
    let label: String
    let value: String
    var unit: String?
    var tint = WorkspaceStyle.ink

    var body: some View {
        VStack(alignment: .leading, spacing: Gap.xs) {
            Text(label).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(WorkspaceStyle.section).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
                if let unit { Text(unit).font(WorkspaceStyle.small).foregroundStyle(WorkspaceStyle.muted) }
            }
        }
        .padding(Gap.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: Corner.base))
        .overlay { RoundedRectangle(cornerRadius: Corner.base).strokeBorder(WorkspaceStyle.border) }
        .accessibilityElement(children: .combine)
    }
}

/// 折线图：线条加浅色面积，数据为空时画一条虚线基线。
struct Sparkline: View {
    let values: [Double]
    var tint = WorkspaceStyle.green
    var fill = WorkspaceStyle.greenTint

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, let maximum = values.max(), maximum > 0 else {
                var baseline = Path()
                baseline.move(to: CGPoint(x: 0, y: size.height - 3))
                baseline.addLine(to: CGPoint(x: size.width, y: size.height - 3))
                context.stroke(baseline, with: .color(WorkspaceStyle.strongBorder), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                return
            }
            let inset: CGFloat = 3
            let usable = size.height - inset * 2
            let points = values.enumerated().map { index, value in
                CGPoint(x: size.width * CGFloat(index) / CGFloat(values.count - 1),
                        y: inset + usable * (1 - CGFloat(value / maximum)))
            }
            var line = Path()
            line.move(to: points[0])
            points.dropFirst().forEach { line.addLine(to: $0) }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .color(fill))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: 窗口

/// 让所在区域可以拖动窗口，双击缩放，用于隐藏标题栏后的顶部区域。
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

// MARK: 领域扩展

extension ToolID {
    static let workspaceOrder: [ToolID] = [.claudeCode, .codex, .antigravity, .cursor, .claudeDesktop, .geminiCLI, .openCode, .pi]

    var formatLabel: String {
        switch self {
        case .codex: return "TOML"
        case .openCode: return "JSONC"
        default: return "JSON"
        }
    }

    /// 工具分布图方块中使用的短名称。
    var shortTitle: String {
        switch self {
        case .claudeCode: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "AntiG"
        case .cursor: return "Cursor"
        case .claudeDesktop: return "Desktop"
        case .geminiCLI: return "Gemini"
        case .openCode: return "OpenCode"
        case .pi: return "Pi"
        case .windsurf: return "Windsurf"
        }
    }
}

extension Transport {
    var formatLabel: String {
        switch self {
        case .stdio: return "STDIO"
        case .http: return "HTTP"
        case .sse: return "SSE"
        }
    }
}

extension MCPServer {
    /// 侧栏和拓扑图里的服务图标，按名称推断用途，推断不出时按传输方式区分。
    var symbolName: String {
        let tokens = id.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // 四个字母以上的关键词按前缀匹配（filesystem、context7），更短的必须整词相同（fs、db、git）。
        func matches(_ keyword: String) -> Bool {
            tokens.contains { $0 == keyword || (keyword.count >= 4 && $0.hasPrefix(keyword)) }
        }
        let hints: [(keywords: [String], symbol: String)] = [
            (["github", "gitlab", "gitea", "git"], "shippingbox"),
            (["file", "fs", "drive", "storage"], "folder"),
            (["postgres", "mysql", "sqlite", "mongo", "redis", "supabase", "sql", "db"], "cylinder.split.1x2"),
            (["browser", "playwright", "puppeteer", "chrome", "fetch", "brave", "web"], "safari"),
            (["docs", "context", "search", "wiki", "notion", "doc"], "books.vertical"),
            (["linear", "jira", "issue", "task", "todo"], "checklist"),
            (["slack", "discord", "mail", "chat"], "bubble.left.and.bubble.right"),
        ]
        if let match = hints.first(where: { $0.keywords.contains(where: matches) }) { return match.symbol }
        return transport.isRemote ? "network" : "terminal"
    }
}

/// 熊猫头像标记。
struct PandaMark: View {
    var size: CGFloat = 28
    var circle = false

    var body: some View {
        Canvas { context, canvasSize in
            let scale = canvasSize.width / 24
            func spot(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
                let rect = CGRect(x: (x - width / 2) * scale, y: (y - height / 2) * scale,
                                  width: width * scale, height: height * scale)
                context.fill(Path(ellipseIn: rect), with: .color(color))
            }
            spot(7, 6.5, 5.5, 5.5, .white)
            spot(17, 6.5, 5.5, 5.5, .white)
            spot(12, 13.5, 14, 14, .white)
            spot(9.25, 12.5, 2.8, 2.8, WorkspaceStyle.ink)
            spot(14.75, 12.5, 2.8, 2.8, WorkspaceStyle.ink)
            spot(12, 15.5, 3.2, 2.2, WorkspaceStyle.ink)
        }
        .frame(width: size * 0.68, height: size * 0.68)
        .frame(width: size, height: size)
        .background(WorkspaceStyle.ink, in: circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size / 4)))
        .accessibilityHidden(true)
    }
}
