// WidgetLogging.swift — LiveStore Phase 7 Wave 5c（Widget）
//
// 扩展日志：与 base AltWidgetLogging 同款——写 App Group 容器内
// `widget.log`（主 App 诊断页可读同一文件），同时打到控制台。
// verbose 开关读 App Group suite 的
// `isLiveStoreWidgetVerboseLoggingEnabled`，未设置时默认开
// （与 base 行为一致，方便真机排查小组件不更新）。

import Foundation

enum WidgetLogging {
    private static let lock = NSLock()
    private static var hasWrittenBootHeader = false

    static let verboseLoggingKey = "isLiveStoreWidgetVerboseLoggingEnabled"

    static var sharedDefaults: UserDefaults? {
        UserDefaults(suiteName: WidgetDataStore.appGroupIdentifier)
    }

    static var isVerboseLoggingEnabled: Bool {
        guard let defaults = sharedDefaults,
              defaults.object(forKey: verboseLoggingKey) != nil else {
            return true
        }
        return defaults.bool(forKey: verboseLoggingKey)
    }

    fileprivate static func logToFile(_ text: String) {
        guard let containerURL = WidgetDataStore.containerURL() else { return }
        let url = containerURL.appendingPathComponent(WidgetDataStore.logFileName)

        lock.lock()
        defer { lock.unlock() }

        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }

        let fd = handle.fileDescriptor
        flock(fd, LOCK_EX)
        defer { flock(fd, LOCK_UN) }

        handle.seekToEndOfFile()

        if !hasWrittenBootHeader {
            hasWrittenBootHeader = true
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            let header = """

            ===================================================
            |              Widget is Starting up              |
            ===================================================
            | \(formatter.string(from: Date())) |
            ===================================================

            """
            if let data = header.data(using: .utf8) {
                handle.write(data)
            }
        }

        if let data = (text + "\n").data(using: .utf8) {
            handle.write(data)
        }
    }
}

private func widgetLogTimestamp() -> String {
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
    formatter.locale = Locale(identifier: "en_US_POSIX")
    return formatter.string(from: Date())
}

func widgetDebugLog(_ text: @autoclosure () -> String) {
    let formatted = "\(widgetLogTimestamp()) [D]: \(text())"
    print(formatted)
    WidgetLogging.logToFile(formatted)
}

func widgetVerboseLog(_ text: @autoclosure () -> String) {
    guard WidgetLogging.isVerboseLoggingEnabled else { return }
    let formatted = "\(widgetLogTimestamp()) [V]: \(text())"
    print(formatted)
    WidgetLogging.logToFile(formatted)
}
