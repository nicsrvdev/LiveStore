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

extension View {
    /// 根页调用一次：为主导航栈安装边缘右划返回的放行判定。
    func interactivePopGestureInstalled() -> some View {
        background(InteractivePopProbe())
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
        guard let navigationController,
              gestureRecognizer
                === navigationController.interactivePopGestureRecognizer,
              // 栈深 1（首页）无处可退；转场进行中不重复触发。
              navigationController.viewControllers.count > 1,
              navigationController.transitionCoordinator == nil
        else { return false }
        return true
    }
}
