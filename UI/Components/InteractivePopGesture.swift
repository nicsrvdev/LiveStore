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
// - 主设置页（SettingsView）挂禁用探针：出现时把自己所在的栈
//   条目 VC 登记为禁用，消失时注销。主设置页只能点左上角返回。
// - 其余各级页面（分类详情、设置子页、关于、健康、历史及更深
//   层级）不挂任何东西，默认放行：右划回上一级（栈的 pop 语义
//   本身保证不会越级退出设置）。首页其余子页同理恢复右划；
//   栈深为 1（首页本身）时不放行。
// - sheet（登录、安装等）有自己的 NavigationStack，探针只装在
//   主栈上，不触碰 sheet 的手势与下拉关闭。
// - 与 ScrollView 的关系：pop 是屏幕边缘 pan，系统按触点位置
//   优先于纵向滚动；主设置页 shouldBegin 返回 false 时触摸原样
//   落到 ScrollView，不影响滚动。

extension View {
    /// 根页调用一次：为主导航栈安装边缘右划返回的放行判定。
    func interactivePopGestureInstalled() -> some View {
        background(InteractivePopProbe(disablesPopForHost: false))
    }

    /// 主设置页调用：本页禁用边缘右划返回（只能点左上角返回），
    /// 其下各级子页不受影响。
    func interactivePopGestureDisabled() -> some View {
        background(InteractivePopProbe(disablesPopForHost: true))
    }
}

/// 探针：不可见、不可点，只借 VC 层级找到所属导航栈与栈条目。
private struct InteractivePopProbe: UIViewControllerRepresentable {
    let disablesPopForHost: Bool

    func makeUIViewController(
        context: Context
    ) -> InteractivePopProbeViewController {
        let controller = InteractivePopProbeViewController()
        controller.disablesPopForHost = disablesPopForHost
        return controller
    }

    func updateUIViewController(
        _ controller: InteractivePopProbeViewController,
        context: Context
    ) {
        controller.disablesPopForHost = disablesPopForHost
        controller.apply()
    }
}

private final class InteractivePopProbeViewController: UIViewController {
    var disablesPopForHost = false
    /// 已登记为禁用的栈条目 VC（弱引用，注销时精确移除）。
    private weak var registeredHost: UIViewController?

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

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 进子页、点返回回首页、被全屏覆盖都走这里注销；
        // sheet 呈现不触发本页 willDisappear，登记保持，
        // sheet 关闭后主设置页仍禁用，符合预期。
        // 交互 pop 被取消时系统会反向派发 willDisappear，
        // 登记随之撤销，不会误伤子页。
        unregisterHost()
    }

    /// 安装放行判定；禁用探针另把本页栈条目登记为禁用。
    /// 被子页覆盖期间 SwiftUI 更新也可能调到这里：登记只按
    /// 「栈顶 VC 是否为登记对象」判定，覆盖期间栈顶是子页，
    /// 不受登记影响。
    func apply() {
        guard let navigationController else { return }
        InteractivePopGestureController.shared.install(
            on: navigationController
        )
        guard disablesPopForHost else { return }
        guard let host = stackEntryViewController else { return }
        if registeredHost !== host {
            unregisterHost()
            registeredHost = host
        }
        InteractivePopGestureController.shared.registerDisabled(host)
    }

    private func unregisterHost() {
        guard let registeredHost else { return }
        InteractivePopGestureController.shared
            .unregisterDisabled(registeredHost)
        self.registeredHost = nil
    }

    /// 本页在导航栈中的条目 VC：父链上直接挂在
    /// UINavigationController 下的那一层（SwiftUI 的 hosting VC）。
    private var stackEntryViewController: UIViewController? {
        var current: UIViewController = self
        while let parent = current.parent,
              !(parent is UINavigationController) {
            current = parent
        }
        return current.parent is UINavigationController ? current : nil
    }
}

/// 主导航栈 pop 手势的放行判定（单例，App 生命周期内常驻；
/// 只弱引用导航栈与禁用页，不形成保留环）。
private final class InteractivePopGestureController:
    NSObject, UIGestureRecognizerDelegate
{
    static let shared = InteractivePopGestureController()

    private weak var navigationController: UINavigationController?
    private let disabledHosts =
        NSHashTable<UIViewController>.weakObjects()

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

    func registerDisabled(_ host: UIViewController) {
        disabledHosts.add(host)
    }

    func unregisterDisabled(_ host: UIViewController) {
        disabledHosts.remove(host)
    }

    func gestureRecognizerShouldBegin(
        _ gestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let navigationController,
              gestureRecognizer
                === navigationController.interactivePopGestureRecognizer,
              // 栈深 1（首页）无处可退；转场进行中不重复触发；
              // 栈顶是主设置页时禁用（只能点左上角返回）。
              navigationController.viewControllers.count > 1,
              navigationController.transitionCoordinator == nil,
              let top = navigationController.topViewController,
              !disabledHosts.contains(top)
        else { return false }
        return true
    }
}
