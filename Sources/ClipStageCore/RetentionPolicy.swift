import Foundation

/// 保留策略：活跃窗口 20 条（默认当前激活 = 最新一条），其余 3 天内降级到“记录”，
/// 记录从下放时间开始计龄，置顶项不计入普通活跃配额。
public struct RetentionPolicy: Equatable, Sendable {
    public var activeCount: Int
    public var recordRetentionDays: Int
    public var now: Date

    public init(activeCount: Int = 20, recordRetentionDays: Int = 3, now: Date = Date()) {
        self.activeCount = activeCount
        self.recordRetentionDays = recordRetentionDays
        self.now = now
    }

    public var activeLimit: Int { max(0,activeCount) }
    public var cutoff: Date { now.addingTimeInterval(-Double(max(0,recordRetentionDays))*86400) }
}
