import AppKit

enum Theme {
    static let width: CGFloat = 380
    static let height: CGFloat = 540
    static let inset: CGFloat = 16
    static let rowHeight: CGFloat = 48
    static let rowStride: CGFloat = 50
    static let panelRadius: CGFloat = 14
    static let cellRadius: CGFloat = 9
    static let headerHeight: CGFloat = 28
    static let searchHeight: CGFloat = 52
    /// 栅格里图标下方的名称：比 caption 小一档，换来长名少截一截
    static let gridLabelSize: CGFloat = 10
    static let footerHeight: CGFloat = 40
    /// 收起态：搜索框与页脚折起来，只剩计数栏 + 一行图标（16 上内距 + 56 行高 + 12 行距）
    static let collapsedRowHeight: CGFloat = 84
    /// 收起态面板高：6 顶距 + 26 计数栏 + 4 间距 + 一行图标
    static let collapsedPanelHeight: CGFloat = 120

    /// 语义字号档位（macOS 无 Dynamic Type，档位点数对齐系统控件尺寸，集中在此便于统一调整）
    enum TypeRole {
        /// 辅助说明 / 状态点旁的小字
        case caption
        /// 正文、按钮、列表标签
        case body
        /// 分区标题、搜索框
        case head
        /// 空态大标题、行主标题
        case title

        var pointSize: CGFloat {
            switch self {
            case .caption: 11
            case .body: 12
            case .head: 13
            case .title: 16
            }
        }
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: size, weight: weight)
    }

    static func font(_ role: TypeRole, _ weight: NSFont.Weight = .regular) -> NSFont {
        .systemFont(ofSize: role.pointSize, weight: weight)
    }

    static var primary: NSColor { .labelColor }
    static var secondary: NSColor { .secondaryLabelColor }
    static var tertiary: NSColor { .tertiaryLabelColor }
    static var hoverFill: NSColor { .labelColor.withAlphaComponent(0.09) }
    /// hover 时的细描边，让「可点」比纯填充更好读
    static var hoverStroke: NSColor { .labelColor.withAlphaComponent(0.08) }
    /// 分区之间的分隔线：比 hover 略重，但不该借用 hover 的语义
    static var separator: NSColor { .labelColor.withAlphaComponent(0.08) }
    static var pressFill: NSColor { .labelColor.withAlphaComponent(0.16) }
    /// 「已收纳」状态点颜色，跟随系统强调色，不写死品牌色
    static var stateDot: NSColor { .controlAccentColor }
    /// 未读角标：与系统 App 图标角标同色，语义固定，不跟强调色跑
    static var badge: NSColor { .systemRed }
    static let badgeSize: CGFloat = 8
    static let animationDuration: TimeInterval = 0.2
}

/// 动效 token：时长、缓动曲线、缩放档位集中在此，避免各处写死。
/// 时长均为 200ms 量级；缓动曲线统一走 easeOut / 回弹弹簧。
enum Motion {
    /// 退场 / 按压反馈
    static let fast: TimeInterval = 0.15
    /// 常规让位、内容淡入
    static let standard: TimeInterval = 0.2
    /// 落位回弹（带轻微过冲）
    static let spring: TimeInterval = 0.28

    /// 入场起始缩放
    static let enterScale: CGFloat = 0.88
    /// 抓起（拖动中）放大
    static let dragScale: CGFloat = 1.06
    /// hover 高亮淡入
    static let hover: TimeInterval = 0.12
    /// 按压下沉 / 松手回弹
    static let press: TimeInterval = 0.12
    /// 按压时图标缩到的比例
    static let pressScale: CGFloat = 0.96

    /// 系统「减弱动态效果」：几何动画降为瞬时，只保留淡入淡出
    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// easeOutCubic：先快后慢
    static func easeOut(_ t: CGFloat) -> CGFloat {
        1 - pow(1 - min(max(t, 0), 1), 3)
    }

    /// easeOutBack：落位轻微过冲后回弹（碰撞回弹感）
    static func spring(_ t: CGFloat) -> CGFloat {
        let x = min(max(t, 0), 1)
        let c: CGFloat = 2.2
        return 1 + (c + 1) * pow(x - 1, 3) + c * pow(x - 1, 2)
    }
}

extension NSTextField {
    static func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = Theme.font(size, weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.allowsDefaultTighteningForTruncation = true
        return field
    }

    static func label(_ text: String, role: Theme.TypeRole, weight: NSFont.Weight = .regular, color: NSColor) -> NSTextField {
        label(text, size: role.pointSize, weight: weight, color: color)
    }
}

extension NSView {
    func pin(_ child: NSView, to edges: NSEdgeInsets) {
        child.translatesAutoresizingMaskIntoConstraints = false
        addSubview(child)
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: leadingAnchor, constant: edges.left),
            child.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -edges.right),
            child.topAnchor.constraint(equalTo: topAnchor, constant: edges.top),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -edges.bottom)
        ])
    }
}
