// DownloadCircleState.swift — LiveStore Phase 3 Wave 5：下载圆圈状态与吸附几何。
//
// 纯值类型，逐字移植 base（5620f55 / bba2709）`LCDownloadView.swift` 里
// 下载圆圈修饰符的几何与持久化（`lc.downloadCircle.relX` / `relY` /
// `snappedEdge`，标准 suite；-1 = 未设置），不含任何视图代码：
// - 圆圈固定 44pt，拖出边缘吸附后只显示 %（紧凑形态）；
// - 拖拽最少 8pt 才起效，前 8pt 扣除、手指 1:1 跟随；
// - 松手在距左右边缘 72pt 内吸附到边缘（圆心距边 26pt，
//   即 44pt 圆 + 4pt 边距），否则停在落点（X 方向夹在屏内）；
// - Y 方向夹在状态栏/刘海之下、标签栏（49）+ 底部安全区之上；
// - 默认位置右下、标签栏上方。
// 持久化键与 base 完全一致；UI 层（Phase 7）只读 `center(in:safeAreaInsets:)`
// 与 `snapTarget(for:in:safeAreaInsets:)`。
import Foundation
import UIKit

/// 下载圆圈的位置状态（可持久化，标准 suite）。
public struct DownloadCircleState: Equatable, Sendable {

    /// 圆圈直径（固定 44pt，拖拽与吸附全程不变）。
    public static let diameter: CGFloat = 44
    /// 距左右边缘多近算吸附。
    public static let snapThreshold: CGFloat = 72
    /// 吸附后圆心距边缘的距离（44pt 圆 + 4pt 边距）。
    public static let snappedCenterInset: CGFloat = 26
    /// 圆心距屏幕边缘的最小距离（22 半径 + 4pt 边距）。
    public static let edgeMargin: CGFloat = 26
    /// 标签栏高度（圆圈 Y 下限用）。
    public static let tabBarHeight: CGFloat = 49

    /// 圆心相对位置（0...1）；-1 表示未设置过。
    public var relX: Double
    public var relY: Double
    /// 吸附的边："" / "left" / "right"。
    public var snappedEdge: String

    public init(relX: Double = -1, relY: Double = -1, snappedEdge: String = "") {
        self.relX = relX
        self.relY = relY
        self.snappedEdge = snappedEdge
    }

    // MARK: - Persistence

    public static let relXKey = "lc.downloadCircle.relX"
    public static let relYKey = "lc.downloadCircle.relY"
    public static let snappedEdgeKey = "lc.downloadCircle.snappedEdge"

    public init(defaults: UserDefaults) {
        self.relX = defaults.double(forKey: Self.relXKey)
        // double(forKey:) 对未设置的键返回 0，与 base 的 @AppStorage
        // 默认 -1 不一致；用 object 区分“未设置”。
        if defaults.object(forKey: Self.relXKey) == nil { self.relX = -1 }
        self.relY = defaults.double(forKey: Self.relYKey)
        if defaults.object(forKey: Self.relYKey) == nil { self.relY = -1 }
        self.snappedEdge = defaults.string(forKey: Self.snappedEdgeKey) ?? ""
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(relX, forKey: Self.relXKey)
        defaults.set(relY, forKey: Self.relYKey)
        defaults.set(snappedEdge, forKey: Self.snappedEdgeKey)
    }

    // MARK: - Geometry

    /// 是否有保存过的位置。
    public var hasSavedPosition: Bool {
        relX >= 0 && relY >= 0
    }

    /// 首次布局的圆心：保存过的位置（旋转/尺寸变化后重夹），否则默认
    /// 右下、标签栏上方。
    public func center(in size: CGSize, safeAreaInsets: UIEdgeInsets) -> CGPoint {
        if hasSavedPosition {
            return clamp(
                CGPoint(x: relX * size.width, y: relY * size.height),
                in: size, safeAreaInsets: safeAreaInsets
            )
        }
        return CGPoint(
            x: size.width - 48,
            y: size.height - safeAreaInsets.bottom - Self.tabBarHeight - 48
        )
    }

    /// 尺寸变化后把圆心保持在屏内；吸附态 X 固定在吸附边。
    public func clamp(_ center: CGPoint, in size: CGSize, safeAreaInsets: UIEdgeInsets) -> CGPoint {
        var clamped = center
        if snappedEdge.isEmpty {
            clamped.x = max(Self.edgeMargin, min(size.width - Self.edgeMargin, center.x))
        } else {
            clamped.x = Self.snappedCenterX(edge: snappedEdge, in: size)
        }
        clamped.y = Self.clampedCircleY(center.y, in: size, safeAreaInsets: safeAreaInsets)
        return clamped
    }

    /// 松手时的落点：Y 先夹好；X 在距左右边缘阈值内吸附到边缘，
    /// 否则停在落点（X 夹在屏内）。
    public static func snapTarget(for center: CGPoint, in size: CGSize, safeAreaInsets: UIEdgeInsets) -> (center: CGPoint, edge: String) {
        let clampedY = clampedCircleY(center.y, in: size, safeAreaInsets: safeAreaInsets)
        if center.x < snapThreshold {
            return (CGPoint(x: snappedCenterX(edge: "left", in: size), y: clampedY), "left")
        }
        if center.x > size.width - snapThreshold {
            return (CGPoint(x: snappedCenterX(edge: "right", in: size), y: clampedY), "right")
        }
        let clampedX = max(edgeMargin, min(size.width - edgeMargin, center.x))
        return (CGPoint(x: clampedX, y: clampedY), "")
    }

    /// 上：状态栏 / 刘海之下；下：标签栏（49）+ 底部安全区之上，
    /// 圆圈绝不盖住标签栏与 Home 指示条。
    public static func clampedCircleY(_ y: CGFloat, in size: CGSize, safeAreaInsets: UIEdgeInsets) -> CGFloat {
        let minY = safeAreaInsets.top + diameter
        let maxY = size.height - safeAreaInsets.bottom - tabBarHeight - diameter
        return max(minY, min(maxY, y))
    }

    /// 吸附态圆心 X：左 26，右为屏宽 - 26。
    public static func snappedCenterX(edge: String, in size: CGSize) -> CGFloat {
        edge == "left" ? snappedCenterInset : size.width - snappedCenterInset
    }

    /// 拖拽手势的跟随偏移：前 8pt 扣除，之后手指 1:1；8pt 内不动。
    public static func dragOffset(for translation: CGSize) -> CGSize {
        let distance = hypot(translation.width, translation.height)
        guard distance > 8 else { return .zero }
        let scale = (distance - 8) / distance
        return CGSize(width: translation.width * scale, height: translation.height * scale)
    }

    /// 展开成胶囊时的宽度：旧底部卡片宽度的一半
    /// （卡片为全宽减 24pt 横向边距）。
    public static func pillWidth(in size: CGSize) -> CGFloat {
        (size.width - 24) / 2
    }
}
