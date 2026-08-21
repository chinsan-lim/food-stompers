import Foundation

/// Guards against a slow, stale search response overwriting the results
/// of a newer, faster one during debounced type-ahead search. Not
/// thread-safe by itself — confine an instance to a single actor/queue
/// (e.g. the `@MainActor` view model that owns the search UI).
public final class SearchRequestSequencer {
    private var latestIssuedSequence = 0

    public init() {}

    /// Call when starting a new search request; returns the sequence
    /// number to tag that request with.
    public func nextSequence() -> Int {
        latestIssuedSequence += 1
        return latestIssuedSequence
    }

    /// Call when a response comes back. True if still the most recent
    /// request issued (safe to apply); false if stale (discard it).
    public func isCurrent(sequence: Int) -> Bool {
        sequence == latestIssuedSequence
    }
}
