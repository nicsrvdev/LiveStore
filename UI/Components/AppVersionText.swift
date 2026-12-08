import Foundation

// MARK: - AppVersionText（版本行派生）
//
// 版本行一律从 Bundle 派生，不写死：`Version <CFBundleShortVersionString>
// (<CFBundleVersion>)`。发布包的 CFBundleVersion 由 CI 打包脚本写成
// workflow run number（scripts/ci/package_ipa.sh），本地构建取
// CURRENT_PROJECT_VERSION。任一字段缺失时只显示已有部分，
// 两者皆缺时显示 "Version —"，不编造版本号。

enum AppVersionText {
    /// 由短版本与构建号拼版本行（纯函数，供测试钉死格式）。
    static func make(shortVersion: String?, build: String?) -> String {
        let short = shortVersion?.trimmingCharacters(in: .whitespaces)
        let buildNumber = build?.trimmingCharacters(in: .whitespaces)
        switch (short?.isEmpty == false ? short : nil,
                buildNumber?.isEmpty == false ? buildNumber : nil) {
        case let (short?, build?):
            return "Version \(short) (\(build))"
        case let (short?, nil):
            return "Version \(short)"
        case let (nil, build?):
            return "Version (\(build))"
        case (nil, nil):
            return "Version —"
        }
    }

    /// 当前 App 的版本行（读主 Bundle 的 Info.plist 字段）。
    static var current: String {
        let info = Bundle.main.infoDictionary
        return make(
            shortVersion: info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String
        )
    }

    /// 当前 App 的 Bundle ID（读主 Bundle；缺失时为 "—"）。
    static var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "—"
    }
}
