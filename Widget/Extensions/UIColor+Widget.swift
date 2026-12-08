// UIColor+Widget.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 十六进制色调解析（快照 `tintColorHex` 用）。base 的
// `UIColor(hexString:)` 在 AltStore 侧，扩展不能引用，
// 在此自备同语义实现：支持 `#RRGGBB` / `RRGGBB` / `#RRGGBBAA`，
// 解析失败返回 nil 走默认渐变，不猜颜色。

import UIKit

extension UIColor {
    convenience init?(widgetHexString hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") {
            value.removeFirst()
        }
        guard value.count == 6 || value.count == 8,
              let number = UInt64(value, radix: 16) else {
            return nil
        }
        let red: CGFloat
        let green: CGFloat
        let blue: CGFloat
        let alpha: CGFloat
        if value.count == 8 {
            red = CGFloat((number >> 24) & 0xFF) / 255
            green = CGFloat((number >> 16) & 0xFF) / 255
            blue = CGFloat((number >> 8) & 0xFF) / 255
            alpha = CGFloat(number & 0xFF) / 255
        } else {
            red = CGFloat((number >> 16) & 0xFF) / 255
            green = CGFloat((number >> 8) & 0xFF) / 255
            blue = CGFloat(number & 0xFF) / 255
            alpha = 1
        }
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }
}
