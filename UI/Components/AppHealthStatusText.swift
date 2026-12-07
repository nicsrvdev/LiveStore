import SwiftUI

// MARK: - AppHealthStatusText（健康状态文字）
//
// 原型：COMPONENT_GUIDELINES §6.2，类名 `.hstatus`。
// 14.5/600，右对齐；ok 绿、bad 红、unk 橙（见 UI 规格 §3.3）。
// 健康屏各检查行右侧；刷新头绿点是其圆点版（10pt 实心圆，见 AppRefreshHeader）。
// checking（检查中）为灰点/灰字，来自健康屏脚注结论规则。

struct AppHealthStatusText: View {
    enum Status {
        case ok
        case bad
        case unknown
        case checking
    }

    let status: Status
    let text: String

    init(status: Status, text: String) {
        self.status = status
        self.text = text
    }

    private var color: Color {
        switch status {
        case .ok: return AppColors.success
        case .bad: return AppColors.danger
        case .unknown: return AppColors.warning
        case .checking: return AppColors.tertiaryLabel
        }
    }

    var body: some View {
        Text(text)
            .font(.system(size: 14.5, weight: .semibold))
            .foregroundStyle(color)
            .multilineTextAlignment(.trailing)
    }
}
