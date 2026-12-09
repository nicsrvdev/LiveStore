import SwiftUI

// MARK: - AppBottomCount（底部计数）
//
// 原型：COMPONENT_GUIDELINES §9（`.bottomcount`），SCREEN_INVENTORY Screen 1。
// 13pt 第三级文字，居中。
// Phase 7 Wave 3：计数为应用总数（搜索过滤不影响）；
// 三击显隐隐藏应用的手势由调用方（HomeView）挂在本组件外层。
// srv UI 清单 7：总数后不写隐藏应用数，只显示总数
// （三击显隐手势保留，见 HomeView）。

struct AppBottomCount: View {
    /// 应用总数（由真实列表派生，搜索过滤不影响）。
    let visibleCount: Int

    init(visibleCount: Int) {
        self.visibleCount = visibleCount
    }

    var body: some View {
        Text(countText)
            .font(AppFont.secondary())
            .foregroundStyle(AppColors.tertiaryLabel)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private var countText: String {
        LS("home.bottom.count")
            .replacingOccurrences(of: "%lld", with: "\(visibleCount)")
    }
}
