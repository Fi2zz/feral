import SwiftUI
import UIKit

extension View {
    /// 找回隐藏导航栏时被 SwiftUI 关掉的系统边缘返回手势。
    ///
    /// 详情页用 `.toolbar(.hidden, for: .navigationBar)` 自绘顶栏后，
    /// `UINavigationController.interactivePopGestureRecognizer` 不再生效。
    /// 这里把它重新启用，并换上一个只放行「栈里还有上一页」的 delegate。
    func enablesInteractivePopGesture() -> some View {
        background(InteractivePopGestureInstaller())
    }
}

private struct InteractivePopGestureInstaller: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UIViewController {
        Installer()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}

    private final class Installer: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            install()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            install()
        }

        private func install() {
            guard let navigationController,
                  let gesture = navigationController.interactivePopGestureRecognizer
            else { return }
            gesture.isEnabled = true
            gesture.delegate = PopGestureDelegate.shared
        }
    }

    /// 手势的 delegate 是 weak：单例一直持有自己，详情页出栈后也不会变回 nil。
    /// 无状态，从手势所在的视图找导航栈，所以多个导航栈可以共用。
    @MainActor
    private final class PopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
        static let shared = PopGestureDelegate()

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController = Self.navigationController(for: gestureRecognizer) else {
                return false
            }
            // 栈里只有根页时不能开始，否则根页也会被拖动，界面卡死。
            return navigationController.viewControllers.count > 1
                && navigationController.transitionCoordinator == nil
        }

        private static func navigationController(
            for gestureRecognizer: UIGestureRecognizer
        ) -> UINavigationController? {
            var responder: UIResponder? = gestureRecognizer.view
            while let current = responder {
                if let navigationController = current as? UINavigationController {
                    return navigationController
                }
                responder = current.next
            }
            return nil
        }
    }
}
