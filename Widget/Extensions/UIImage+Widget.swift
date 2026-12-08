// UIImage+Widget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 图标缩放（base 的 `UIImage.resizing(to:)` 在 AltStore 侧，
// 扩展自备同语义实现）：1024×1024 图标在小组件预览里超限，
// 界面按 97% 缩放后渲染；缩放失败返回 nil，调用方回退原图。

import UIKit

extension UIImage {
    func widgetResizing(to size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// 97% 缩放版（小组件预览尺寸上限规避，与 base 一致）。
    var widgetPreviewSafe: UIImage {
        let size = CGSize(width: size.width * 0.97, height: size.height * 0.97)
        return widgetResizing(to: size) ?? self
    }
}
