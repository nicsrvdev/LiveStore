// LiveStoreWidgetBundle.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// Widget 扩展入口：应用状态（systemSmall）+ 锁屏文字 / 图标
// （accessoryCircular）+ 活动应用列表（systemMedium），
// 与 base AltWidget 的四种小组件一一对应。

import SwiftUI
import WidgetKit

@main
struct LiveStoreWidgetBundle: WidgetBundle {
    var body: some Widget {
        AppDetailWidget()
        IconLockScreenWidget()
        TextLockScreenWidget()
        ActiveAppsWidget()
    }
}
