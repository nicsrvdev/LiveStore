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
// Phase 7 Wave 2：直接吃步进卡模型 StepProgressState——步序以模型
// 为准（下载 4 步 / Wi-Fi 刷新 4 步 / 跳转刷新 6 步，开关步
// 只在真的会开关数据时出现），废弃 Phase 1 的静态 7 步表。
// 管线阶段经 advance(stage:) 推进 currentIndex；说明文字由
// 当前步派生，不由调用方编造。

struct AppStepCard: View {
    enum StepState {
        case done
        case current
        case todo
        case failed
    }

    let state: StepProgressState

    init(state: StepProgressState) {
        self.state = state
    }

    /// 卡标题（按步序种类）。
    private var title: String {
        switch state.kind {
        case .download: return LS("stepcard.title.download")
        case .refreshWiFi: return LS("stepcard.title.refresh")
        case .refreshJumps: return LS("stepcard.title.cellular")
        }
    }

    /// 步骤标题（模型 titleKey 本地化）。
    private var stepTitles: [String] {
        state.kind.steps.map { LS($0.titleKey) }
    }

    /// 说明文字：当前步 / 失败步 / 已完成，由模型状态派生。
    private var note: String {
        if state.isFailed {
            let step = stepTitles[min(state.currentIndex, stepTitles.count - 1)]
            return LS("stepcard.note.failed").replacingOccurrences(of: "%@", with: step)
        }
        if state.isFinished {
            return LS("stepcard.note.finished")
        }
        // P8-036 自装兜底：说明覆盖（如上划回桌面提示）
        // 优先于当前步派生文案。
        if let noteOverrideKey = state.noteOverrideKey {
            return LS(noteOverrideKey)
        }
        let step = stepTitles[min(state.currentIndex, stepTitles.count - 1)]
        return LS("stepcard.note.running").replacingOccurrences(of: "%@", with: step)
    }

    private func stepState(for index: Int) -> StepState {
        if state.isFailed {
            if index == state.currentIndex { return .failed }
            return index < state.currentIndex ? .done : .todo
        }
        if state.isFinished { return .done }
        if index < state.currentIndex { return .done }
        if index == state.currentIndex { return .current }
        return .todo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(AppColors.label)
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(stepTitles.enumerated()), id: \.offset) { index, step in
                    stepColumn(index: index, title: step)
                    if index < stepTitles.count - 1 {
                        stepLine(after: index)
                    }
                }
            }
            Text(note)
                .font(AppFont.small())
                .foregroundStyle(state.isFailed ? AppColors.danger : AppColors.secondaryLabel)
        }
        .padding(.init(top: 14, leading: 14, bottom: 12, trailing: 14))
        .background(AppColors.groupBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }

    @ViewBuilder
    private func stepColumn(index: Int, title: String) -> some View {
        let current = stepState(for: index)
        VStack(spacing: 4) {
            stepDot(state: current)
            Text(title)
                .font(AppFont.stepLabel())
                .fontWeight(current == .current || current == .failed ? .bold : .regular)
                .foregroundStyle(stepLabelColor(state: current))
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
        let color: Color
        switch stepState(for: index) {
        case .failed:
            color = AppColors.danger
        case .done:
            color = AppColors.accent
        case .current, .todo:
            color = Color(.systemGray4)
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
