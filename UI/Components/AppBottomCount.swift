import SwiftUI

// MARK: - AppBottomCount（底部计数）
//
// 原型：COMPONENT_GUIDELINES §9（`.bottomcount`），SCREEN_INVENTORY Screen 1。
// 13pt 第三级文字，居中。
// Phase 7 Wave 3：计数为应用总数（搜索过滤不影响）+ 隐藏数；
// 三击显隐隐藏应用的手势由调用方（HomeView）挂在本组件外层。

struct AppBottomCount: View {
    /// 应用总数（由真实列表派生，搜索过滤不影响）。
    let visibleCount: Int
    /// 隐藏应用数（nil 或 0 时不显示隐藏段）。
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
