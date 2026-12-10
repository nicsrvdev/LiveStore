import SwiftUI
import UIKit

// MARK: - InteractivePopGesture（边缘右划返回，P8-014）
//
// 全 App 自定义顶栏 + `.toolbar(.hidden, for: .navigationBar)`，
// 系统导航栏隐藏后 UIKit 的 interactivePopGestureRecognizer 被
// 系统 delegate 挡下，边缘右划返回失效。
//
// 做法（不改任何页面观感）：
// - 根页（HomeView）挂探针，把主导航栈的 pop 手势 delegate 换成
//   本文件控制器并保持 isEnabled = true；放行与否只由
//   gestureRecognizerShouldBegin 判定，不开关 isEnabled——
//   避免在交互转场途中禁用识别器把转场掐断。
// - 所有子页（含设置首页，srv UI 清单第 1 条推翻 P8-014 的主
//   设置页禁用决定）默认放行：右划回上一级（栈的 pop 语义本身
//   保证不会越级退出设置）；栈深为 1（首页本身）时不放行。
// - sheet（登录、安装等）有自己的 NavigationStack，探针只装在
//   主栈上，不触碰 sheet 的手势与下拉关闭。
// - 与 ScrollView 的关系：pop 是屏幕边缘 pan，系统按触点位置
//   优先于纵向滚动。
// - 与 List 左划删除的关系（srv 2026-12-11 刷新记录页
//   左边缘右划返回失效）：换掉系统 delegate 后，系统
//   原有的手势失败关系一并丢失，List 的 swipeActions
//   pan 可抢先于边缘 pop（ScrollView 的 pan 本就礼让
//   边缘手势，故设置页正常、记录页失效）。故显式恢复：
//   非边缘 pan 必须等 pop 失败才开始。触点不在左边缘
//   或向左划（删单条）时 pop 立即失败，删除照常；
//   左边缘向右划时 pop 胜出、删除不触发——方向与
//   触点位置双重区分，不冲突。记录页另挂探针，在其
//   出现时重申安装（与 GuestAppSettingsView 同口径）。

/// pop 放行与失败关系的纯判定（单测钉死，UIKit 类型
/// 只在控制器里翻译成布尔）。
enum InteractivePopDecision {
    /// 放行：必须是主栈的 pop 识别器、栈深大于 1
    /// （首页无处可退）、且无转场进行中。
    static func shouldBegin(
        isPopRecognizer: Bool,
        stackDepth: Int,
        isTransitioning: Bool
    ) -> Bool {
        isPopRecognizer && stackDepth > 1 && !isTransitioning
    }

    /// 其它 pan（List 左划删除 / 滚动）是否必须等 pop
    /// 失败：非边缘 pan 是，边缘 pan 本身否（不自等）。
    static func shouldBeRequiredToFailBy(
        otherIsPan: Bool,
        otherIsEdgePan: Bool
    ) -> Bool {
        otherIsPan && !otherIsEdgePan
    }
}

/// 页面自带左边缘右划返回的纯判定（单测钉死）：触点须
/// 在左边缘带内、向右位移过阈值、且横向占优（纵向
/// 滚动 / 向左划删单条都不触发）。
enum EdgeSwipeBackDecision {
    /// 左边缘带宽（pt）：与系统边缘手势同量级。
    static let edgeWidth: CGFloat = 24
    /// 触发返回的最小右移（pt）。
    static let minTranslation: CGFloat = 64

    static func shouldGoBack(
        startX: CGFloat,
        translation: CGSize
    ) -> Bool {
        startX <= edgeWidth
            && translation.width >= minTranslation
            && translation.width > abs(translation.height) * 1.5
    }
}

extension View {
    /// 根页调用一次：为主导航栈安装边缘右划返回的放行判定。
    func interactivePopGestureInstalled() -> some View {
        background(InteractivePopProbe())
    }

    /// 页面自带左边缘右划返回（刷新记录页，srv
    /// 2026-12-11）：系统 pop 识别器在 List 左划删除
    /// pan 抢手势时仍可能不触发，故本页再挂一条只认
    /// 左边缘向右划的 simultaneous 手势兜底——触点
    /// 位置 + 方向双重区分，左划删单条（向左）与
    /// 纵向滚动都不触发；触发即 dismiss（与返回按钮
    /// 同路）。系统 pop 若同时触发，dismiss 幂等，
    /// 只退一级。
    func edgeSwipeBack(_ action: @escaping () -> Void) -> some View {
        modifier(EdgeSwipeBackModifier(action: action))
    }
}

private struct EdgeSwipeBackModifier: ViewModifier {
    let action: () -> Void
    /// 本次手势是否已触发（防 onChanged 多帧重复退栈）。
    @State private var triggered = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard !triggered,
                          EdgeSwipeBackDecision.shouldGoBack(
                              startX: value.startLocation.x,
                              translation: value.translation
                          )
                    else { return }
                    triggered = true
                    action()
                }
                .onEnded { _ in triggered = false }
        )
    }
}

/// 探针：不可见、不可点，只借 VC 层级找到所属导航栈。
private struct InteractivePopProbe: UIViewControllerRepresentable {
    func makeUIViewController(
        context: Context
    ) -> InteractivePopProbeViewController {
        InteractivePopProbeViewController()
    }

    func updateUIViewController(
        _ controller: InteractivePopProbeViewController,
        context: Context
    ) {
        controller.apply()
    }
}

private final class InteractivePopProbeViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        apply()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        apply()
    }

    /// 安装放行判定（幂等）。
    func apply() {
        guard let navigationController else { return }
        InteractivePopGestureController.shared.install(
            on: navigationController
        )
    }
}

/// 主导航栈 pop 手势的放行判定（单例，App 生命周期内常驻；
/// 只弱引用导航栈，不形成保留环）。
private final class InteractivePopGestureController:
    NSObject, UIGestureRecognizerDelegate
{
    static let shared = InteractivePopGestureController()

    private weak var navigationController: UINavigationController?

    /// 幂等安装：识别器常开，放行与否交给 shouldBegin。
    func install(on navigationController: UINavigationController) {
        self.navigationController = navigationController
        guard let recognizer =
            navigationController.interactivePopGestureRecognizer
        else { return }
        recognizer.isEnabled = true
        if recognizer.delegate !== self {
            recognizer.delegate = self
        }
    }

    func gestureRecognizerShouldBegin(
        _ gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let navigationController else { return false }
        return InteractivePopDecision.shouldBegin(
            isPopRecognizer: gestureRecognizer
                === navigationController
                    .interactivePopGestureRecognizer,
            // 栈深 1（首页）无处可退；转场中不重复触发。
            stackDepth: navigationController.viewControllers.count,
            isTransitioning:
                navigationController.transitionCoordinator != nil
        )
    }

    /// 恢复系统原有失败关系：List 左划删除 / 滚动等
    /// 非边缘 pan 等 pop 失败才开始（见文件头）。pop
    /// 只在左边缘向右划时成功，左划删单条不受影响。
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer:
            UIGestureRecognizer
    ) -> Bool {
        guard let navigationController,
              gestureRecognizer
                === navigationController.interactivePopGestureRecognizer
        else { return false }
        return InteractivePopDecision.shouldBeRequiredToFailBy(
            otherIsPan: otherGestureRecognizer
                is UIPanGestureRecognizer,
            otherIsEdgePan: otherGestureRecognizer
                is UIScreenEdgePanGestureRecognizer
        )
    }

    /// pop 不等任何其它手势失败，边缘右划立即响应。
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRequireFailureOf otherGestureRecognizer:
            UIGestureRecognizer
    ) -> Bool {
        false
    }

    /// pop 不与其它手势同时识别，避免返回与左划删除
    /// / 滚动同帧叠加。
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer:
            UIGestureRecognizer
    ) -> Bool {
        false
    }
}
