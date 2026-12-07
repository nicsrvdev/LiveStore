import SwiftUI

// MARK: - AppBottomCount（底部计数）
//
// 原型：COMPONENT_GUIDELINES §9（`.bottomcount`），SCREEN_INVENTORY Screen 1。
// 13pt 第三级文字，居中。
// 原型演示：连点 3 次（700ms 内）在「N 个应用」与「N 个应用 · M 个隐藏应用」
// 间切换。Phase 1：计数由真实列表长度派生（空列表即 0 个应用）；
// 隐藏应用计数是业务数据，Phase 1 无数据时不显示隐藏段，
// 也不做连点切换演示——连点行为待 Container 隐藏应用接线后实现。

struct AppBottomCount: View {
    /// 可见应用数（由真实列表派生）。
    let visibleCount: Int
    /// 隐藏应用数（nil = 未知/未接线，不显示隐藏段）。
    let hiddenCount: Int?

    init(visibleCount: Int, hiddenCount: Int? = nil) {
        self.visibleCount = visibleCount
        self.hiddenCount = hiddenCount
    }

    var body: some View {
        Text(countText)
            .font(AppFont.secondary())
            .foregroundStyle(AppColors.tertiaryLabel)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private var countText: String {
        let base = LS("home.bottom.count").replacingOccurrences(of: "%lld", with: "\(visibleCount)")
        if let hiddenCount, hiddenCount > 0 {
            return base + " · " + LS("home.bottom.hidden.count").replacingOccurrences(of: "%lld", with: "\(hiddenCount)")
        }
        return base
    }
}
