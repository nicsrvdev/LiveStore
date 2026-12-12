// LoopbackInterfaceProbe.swift
//
// 回环接口快照探测（getifaddrs）：自动回环开前判断与
// 跳转后轮询确认共用。判定口径：
// - 有接口带 10.7.* IPv4 地址：回环通道已在（手动开的
//   也算），不接管、不关。
// - 无 10.7 地址但有 utun* 接口：隧道在但回环地址未
//   确认，须真连验证（协调器注入的 isLoopbackReady）
//   通了才算就绪。
// - 两者皆无：回环未开，走提示确认跳转。
//
// 本文件只读接口表做纯判定，不连接、不改配置；真连
// 验证不在此层（健康探活在 MinimuxerLoopbackProvider）。

import Darwin
import Foundation

/// 一次接口表快照（接口名 + 其 IPv4 地址，无 IPv4 时
/// 地址为 nil——utun 可能只有 IPv6 / 链路地址，存在性
/// 本身即信号）。
public struct LoopbackInterfaceSnapshot: Sendable, Equatable {

    public struct Interface: Sendable, Equatable {
        public var name: String
        public var ipv4Address: String?

        public init(name: String, ipv4Address: String? = nil) {
            self.name = name
            self.ipv4Address = ipv4Address
        }
    }

    public var interfaces: [Interface]

    public init(interfaces: [Interface]) {
        self.interfaces = interfaces
    }
}

/// 接口快照对回环存在性的结论（纯判定结果）。
public enum LoopbackInterfacePresence: String, Sendable, Equatable {
    /// 有接口带 10.7.* 地址：回环已开。
    case loopbackAddress
    /// 无 10.7 地址但有 utun* 接口：须真连验证。
    case tunnelOnly
    /// 两者皆无：回环未开。
    case none
}

/// 接口探测与纯判定。
public enum LoopbackInterfaceProbe {

    /// 纯判定：10.7.* 地址优先，其次 utun* 存在性。
    public static func classify(
        _ snapshot: LoopbackInterfaceSnapshot
    ) -> LoopbackInterfacePresence {
        var hasTunnel = false
        for interface in snapshot.interfaces {
            if let address = interface.ipv4Address,
               address.hasPrefix("10.7.") {
                return .loopbackAddress
            }
            if interface.name.hasPrefix("utun") {
                hasTunnel = true
            }
        }
        return hasTunnel ? .tunnelOnly : .none
    }

    /// 读当前接口表（getifaddrs）。读不到时返回空快照，
    /// 判定落 `.none`——调用方走提示流程，不假定就绪。
    public static func currentSnapshot() -> LoopbackInterfaceSnapshot {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else {
            return LoopbackInterfaceSnapshot(interfaces: [])
        }
        defer { freeifaddrs(head) }
        var interfaces: [LoopbackInterfaceSnapshot.Interface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor {
            let name = String(cString: entry.pointee.ifa_name)
            var ipv4Address: String?
            if let address = entry.pointee.ifa_addr,
               address.pointee.sa_family == sa_family_t(AF_INET) {
                ipv4Address = address.withMemoryRebound(
                    to: sockaddr_in.self, capacity: 1
                ) { pointer in
                    var sinAddress = pointer.pointee.sin_addr
                    var buffer = [CChar](
                        repeating: 0, count: Int(INET_ADDRSTRLEN)
                    )
                    guard inet_ntop(
                        AF_INET, &sinAddress, &buffer,
                        socklen_t(INET_ADDRSTRLEN)
                    ) != nil else {
                        return nil
                    }
                    return String(cString: buffer)
                }
            }
            interfaces.append(.init(name: name, ipv4Address: ipv4Address))
            cursor = entry.pointee.ifa_next
        }
        return LoopbackInterfaceSnapshot(interfaces: interfaces)
    }
}
