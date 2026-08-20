import Combine
import Foundation

public enum FoodLogSource: String, Codable, Sendable {
    case nutritionix
    case manual
}

public enum SyncState: Equatable, Sendable {
    case pending
    case synced
    case failed
}

public struct FoodLogEntry: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var foodName: String
    public var calories: Double
    public var source: FoodLogSource
    public var stepsCalculated: Int
    public var loggedAt: Date
    public var syncState: SyncState

    public init(
        id: UUID = UUID(),
        foodName: String,
        calories: Double,
        source: FoodLogSource,
        stepsCalculated: Int,
        loggedAt: Date = Date(),
        syncState: SyncState = .pending
    ) {
        self.id = id
        self.foodName = foodName
        self.calories = calories
        self.source = source
        self.stepsCalculated = stepsCalculated
        self.loggedAt = loggedAt
        self.syncState = syncState
    }
}

/// The in-memory, optimistic view of today's log while entries are
/// (re)synced to Supabase in the background. New entries appear and count
/// toward the daily total immediately, before the network round-trip
/// completes — per the spec's "never silently loses an item" requirement.
///
/// `ObservableObject` (rather than a plain class) because the outbox is
/// mutated in place — `markSynced`/`markFailed` change an existing
/// element rather than reassigning the property that holds the outbox.
/// A `@Published` property wrapping a plain class only fires on
/// *reassignment*, so without this the "pending sync"/"sync failed" row
/// indicators would never re-render after their first draw.
public final class FoodLogOutbox: ObservableObject {
    @Published public private(set) var entries: [FoodLogEntry] = []

    public init() {}

    @discardableResult
    public func addPending(_ entry: FoodLogEntry) -> FoodLogEntry {
        entries.append(entry)
        return entry
    }

    /// Marks an entry synced. A retried insert of the same `id` is
    /// idempotent server-side (`ON CONFLICT (id) DO NOTHING`); this just
    /// reflects that outcome in local state.
    public func markSynced(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].syncState = .synced
    }

    public func markFailed(id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].syncState = .failed
    }

    public var hasPendingSync: Bool {
        entries.contains { $0.syncState == .pending }
    }

    /// True while *any* entry has not reached the server — in-flight
    /// (`.pending`) or previously rejected (`.failed`). Sign-out is gated
    /// on this rather than `hasPendingSync`, because a `.failed` entry is
    /// exactly the one that would be lost forever when local state is
    /// torn down.
    public var hasUnsyncedEntries: Bool {
        entries.contains { $0.syncState != .synced }
    }

    /// Entries that need another sync attempt.
    public var failedEntries: [FoodLogEntry] {
        entries.filter { $0.syncState == .failed }
    }

    public func contains(id: UUID) -> Bool {
        entries.contains { $0.id == id }
    }

    /// Total steps needed across all entries currently in the outbox.
    /// Pending, synced, and failed entries all still count — a failed
    /// sync doesn't remove the item from view, per spec.
    public func totalStepsNeeded() -> Int {
        entries.reduce(0) { $0 + $1.stepsCalculated }
    }
}
