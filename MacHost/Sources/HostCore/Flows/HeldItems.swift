import Foundation

/// Notifications a hold state keeps off the feed, grouped by flow and state. In memory only: a
/// crash loses them (accepted); a quit or a flow change releases them as a digest first.
@MainActor
public final class HeldItems {
    public struct Group: Hashable, Sendable {
        public var flow: UUID
        public var node: UUID
        public init(flow: UUID, node: UUID) { self.flow = flow; self.node = node }
    }

    private var groups: [Group: [(itemID: String, item: RankedItem)]] = [:]

    public init() {}

    func hold(_ item: RankedItem, itemID: String, flow: UUID, node: UUID) {
        guard !contains(itemID) else { return }
        groups[Group(flow: flow, node: node), default: []].append((itemID, item))
    }

    func contains(_ itemID: String) -> Bool { group(of: itemID) != nil }

    func group(of itemID: String) -> Group? {
        groups.first { $0.value.contains { $0.itemID == itemID } }?.key
    }

    /// The item ids of a group, so their states can be cleared once the digest is out.
    func itemIDs(in group: Group) -> [String] { groups[group]?.map(\.itemID) ?? [] }

    func release(group: Group) -> [RankedItem] { groups.removeValue(forKey: group)?.map(\.item) ?? [] }

    func releaseAll(flow: UUID) -> [RankedItem] {
        groups.keys.filter { $0.flow == flow }.flatMap { release(group: $0) }
    }

    func releaseEverything() -> [RankedItem] { Array(groups.keys).flatMap { release(group: $0) } }
}
