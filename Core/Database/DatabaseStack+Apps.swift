// DatabaseStack+Apps.swift — LiveStore Phase 7 Wave 3
//
// 已安装应用的显隐 / 停用 / 删除记录操作（首页长按菜单、
// My Apps 长按菜单的真动作）。只动数据库记录：客人应用的
// bundle 删除与 LCAppInfo.plist 显隐同步在 Runtime 层
// （`GuestAppFiles`），侧载应用没有设备卸载命令（回环
// Provider 只支持 installIpa / isAppInstalled），删除侧载
// 只删记录、应用本体仍在设备上，UI 文案如实说明。

import CoreData
import Foundation

extension DatabaseStack {

    /// 设置应用隐藏状态。无记录时返回 false（不新建空行）。
    @discardableResult
    public func setAppHidden(bundleID: String, hidden: Bool) async throws -> Bool {
        try await updateApp(bundleID: bundleID) { object in
            object.setValue(hidden, forKey: "isHidden")
        }
    }

    /// 设置应用活动状态（停用后不参与刷新与 D-11 侧载计数）。
    /// 无记录时返回 false。
    @discardableResult
    public func setAppActive(bundleID: String, active: Bool) async throws -> Bool {
        try await updateApp(bundleID: bundleID) { object in
            object.setValue(active, forKey: "isActive")
        }
    }

    /// 删除一条已安装应用记录（扩展行随 Cascade 一并删除；
    /// 刷新历史行同属 Cascade，随记录删除）。无记录时返回 false。
    @discardableResult
    public func deleteInstalledApp(bundleID: String) async throws -> Bool {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", bundleID)
            request.fetchLimit = 1
            guard let object = try context.fetch(request).first else { return false }
            context.delete(object)
            try context.save()
            return true
        }
    }

    private func updateApp(
        bundleID: String,
        mutate: @escaping @Sendable (NSManagedObject) -> Void
    ) async throws -> Bool {
        let context = newBackgroundContext()
        return try await context.perform {
            let request = NSFetchRequest<NSManagedObject>(entityName: "InstalledApp")
            request.predicate = NSPredicate(format: "%K == %@", "bundleIdentifier", bundleID)
            request.fetchLimit = 1
            guard let object = try context.fetch(request).first else { return false }
            mutate(object)
            try context.save()
            return true
        }
    }
}
