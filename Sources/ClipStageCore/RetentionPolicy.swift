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

    public enum Tier: String, Sendable { case active, record, expired }

    public struct Candidate: Equatable, Sendable {
        public var id: UUID
        public var createdAt: Date
        public var pinned: Bool
        public var lastCopiedAt: Date
        public var deletedAt: Date?
        public var sequence: Int64
        public init(id: UUID, createdAt: Date, pinned: Bool, lastCopiedAt: Date? = nil, deletedAt: Date? = nil, sequence:Int64 = 0) {
            self.lastCopiedAt = lastCopiedAt ?? createdAt
            self.deletedAt = deletedAt
            self.sequence = sequence
            self.id = id; self.createdAt = createdAt; self.pinned = pinned
        }
    }

    public struct Decision: Equatable, Sendable {
        public var keep: [UUID]
        public var expire: [UUID]
        public var tier: [UUID: Tier]
    }

    public var activeLimit: Int { max(0,activeCount) }
    public var cutoff: Date { now.addingTimeInterval(-Double(max(0,recordRetentionDays))*86400) }
    private func newer(_ a:Candidate,_ b:Candidate) -> Bool {
        a.lastCopiedAt == b.lastCopiedAt ? a.sequence > b.sequence : a.lastCopiedAt > b.lastCopiedAt
    }
    @available(*, deprecated, message: "Test reference only. Production retention uses Store.applyRetention.")
    public func decide(_ candidates:[Candidate], recordLimit: Int = 40) -> Decision {
        var decision = Decision(keep:[],expire:[],tier:[:])
        var slots = activeLimit
        var remaining = recordLimit
        let boundary = cutoff
        for item in candidates.sorted(by:newer) {
            var tier:Tier
            if item.pinned { tier = .active }
            else if let deletion = item.deletedAt { tier = deletion < boundary ? .expired : .record }
            else if slots > 0 { slots -= 1; tier = .active }
            else { tier = .record }
            if tier == .record && recordLimit > 0 {
                if remaining == 0 { tier = .expired } else { remaining -= 1 }
            }
            decision.tier[item.id] = tier
            if tier == .expired {decision.expire.append(item.id)} else {decision.keep.append(item.id)}
        }
        return decision
    }
}
