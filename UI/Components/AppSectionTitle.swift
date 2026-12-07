import SwiftUI

// MARK: - AppSectionTitle（分区标题）
//
// 原型：COMPONENT_GUIDELINES §2.3，类名 `.secttl`。
// 13pt / 500，次要文字；边距：上 20pt、下 8pt、左右 4pt；
// 一屏内首个分区上边距 4pt（调用方用 isFirst 控制）。
// 全应用唯一的分区标题样式。

struct AppSectionTitle: View {
    let title: String
    var isFirst: Bool = false

    init(_ title: String, isFirst: Bool = false) {
        self.title = title
        self.isFirst = isFirst
    }

    var body: some View {
        Text(title)
            .font(AppFont.sectionTitle())
            .foregroundStyle(AppColors.secondaryLabel)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.init(top: isFirst ? 4 : 20, leading: 4, bottom: 8, trailing: 4))
    }
}
