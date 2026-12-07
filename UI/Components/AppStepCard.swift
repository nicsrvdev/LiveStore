import SwiftUI

// MARK: - AppStepCard（步骤卡）
//
// 原型：COMPONENT_GUIDELINES §5.3，类名 `.stepcard`。
// 白底圆角 16pt，内边距 14pt 14pt 12pt；标题 15/700；
// 步骤点线图：13pt 圆点 + 2pt 连接线；标签 10.5pt；
// 说明文字 12.5pt 次要文字（失败时红色）。
// 步骤态：done（蓝点 + 蓝线）、current（白芯蓝边点 + 蓝色光晕）、
// todo（灰点 + 灰线）、failed（红点 + 红线，之后步骤全部变灰）。
// 全应用只用一种步骤卡；同一时间只显示一张卡（单任务）。
// 步骤卡上无取消按钮（原型没有；如需取消，需新增设计并登记）。
//
// 流程定义（静态步骤表，来自原型 §5.3；流程切换 chip 是演示工具，
// Phase 1 已删除——真实流程由业务状态驱动，不由用户手动切换）：
//  - refresh  刷新：7 步
//  - download 下载：4 步
//  - direct   直连刷新：4 步
//  - cellular 蜂窝刷新：6 步
// 接线点（Phase 2+）：Refresh 步骤状态机驱动 flow / currentStepIndex /
// failedStepIndex；说明文字由当前步派生。

struct AppStepCard: View {
    enum Flow: Equatable {
        case refresh
        case download
        case direct
        case cellular

        /// 静态步骤表（原型 §5.3）。
        var steps: [String] {
            switch self {
            case .refresh:
                return [
                    LS("step.refresh.prepare"), LS("step.refresh.network"),
                    LS("step.refresh.download"), LS("step.refresh.sign"),
                    LS("step.refresh.install"), LS("step.refresh.verify"),
                    LS("step.refresh.done"),
                ]
            case .download:
                return [
                    LS("step.download.prepare"), LS("step.download.download"),
                    LS("step.download.sign"), LS("step.download.install"),
                ]
            case .direct:
                return [
                    LS("step.direct.prepare"), LS("step.direct.fetchProfile"),
                    LS("step.direct.injectProfile"), LS("step.direct.done"),
                ]
            case .cellular:
                return [
                    LS("step.cellular.prepare"), LS("step.cellular.fetchProfile"),
                    LS("step.cellular.dataOff"), LS("step.cellular.injectProfile"),
                    LS("step.cellular.dataOn"), LS("step.cellular.done"),
                ]
            }
        }

        var title: String {
            switch self {
            case .refresh: return LS("stepcard.title.refresh")
            case .download: return LS("stepcard.title.download")
            case .direct: return LS("stepcard.title.direct")
            case .cellular: return LS("stepcard.title.cellular")
            }
        }
    }

    enum StepState {
        case done
        case current
        case todo
        case failed
    }

    let flow: Flow
    /// 当前步下标（0-based）；nil 表示尚未开始。
    let currentStepIndex: Int?
    /// 失败步下标（nil 表示未失败）；失败步之后的步骤全部变灰（todo）。
    let failedStepIndex: Int?
    let note: String

    init(flow: Flow, currentStepIndex: Int?, failedStepIndex: Int? = nil, note: String) {
        self.flow = flow
        self.currentStepIndex = currentStepIndex
        self.failedStepIndex = failedStepIndex
        self.note = note
    }

    private func state(for index: Int) -> StepState {
        if let failedStepIndex, index == failedStepIndex { return .failed }
        if let failedStepIndex, index > failedStepIndex { return .todo }
        if let currentStepIndex {
            if index < currentStepIndex { return .done }
            if index == currentStepIndex { return .current }
            return .todo
        }
        return .todo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(flow.title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(AppColors.label)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(flow.steps.enumerated()), id: \.offset) { index, step in
                    stepColumn(index: index, title: step)
                    if index < flow.steps.count - 1 {
                        stepLine(after: index)
                    }
                }
            }
            Text(note)
                .font(AppFont.small())
                .foregroundStyle(failedStepIndex == nil ? AppColors.secondaryLabel : AppColors.danger)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }

    @ViewBuilder
    private func stepColumn(index: Int, title: String) -> some View {
        let stepState = state(for: index)
        VStack(spacing: 4) {
            stepDot(state: stepState)
            Text(title)
                .font(AppFont.stepLabel())
                .fontWeight(stepState == .current || stepState == .failed ? .bold : .regular)
                .foregroundStyle(stepLabelColor(state: stepState))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity)
    }

    private func stepDot(state: StepState) -> some View {
        Group {
            switch state {
            case .done:
                Circle().fill(AppColors.accent)
            case .current:
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(AppColors.accent, lineWidth: 2))
                    .shadow(color: AppColors.accent.opacity(0.25), radius: 0)
                    .overlay(Circle().stroke(AppColors.accent.opacity(0.25), lineWidth: 3))
            case .todo:
                Circle().fill(Color(.systemGray4))
            case .failed:
                Circle().fill(AppColors.danger)
            }
        }
        .frame(width: 13, height: 13)
    }

    private func stepLine(after index: Int) -> some View {
        let nextState = state(for: index + 1)
        let color: Color
        switch state(for: index) {
        case .failed: color = AppColors.danger
        case .done, .current: color = nextState == .todo && state(for: index) == .current ? Color(.systemGray4) : AppColors.accent
        case .todo: color = Color(.systemGray4)
        }
        return Rectangle()
            .fill(color)
            .frame(height: 2)
            .frame(maxWidth: .infinity)
            .padding(.top, 5)
    }

    private func stepLabelColor(state: StepState) -> Color {
        switch state {
        case .done: return AppColors.secondaryLabel
        case .current: return AppColors.accent
        case .todo: return AppColors.tertiaryLabel
        case .failed: return AppColors.danger
        }
    }
}
