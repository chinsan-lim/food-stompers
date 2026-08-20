// ios/FoodStompers/FoodStompers/Services/HealthKitService.swift
import Foundation
import HealthKit

@MainActor
final class HealthKitService: ObservableObject {
    @Published var todayStepCount: Int?
    /// iOS never tells an app whether read access was specifically denied
    /// (only whether the authorization prompt has been shown). This is a
    /// heuristic: true only after we've requested authorization AND a
    /// plausible step-count query has returned nothing over a reasonable
    /// number of attempts — not a definitive "denied" flag.
    @Published var readAccessLikelyDenied = false

    private let healthStore = HKHealthStore()
    private var observerQuery: HKObserverQuery?
    private var queryAttemptsWithNoData = 0
    private let maxAttemptsBeforeAssumingDenied = 3
    private let hasRequestedDefaultsKey = "healthKitPermissionRequested"

    private var stepCountType: HKQuantityType {
        HKQuantityType.quantityType(forIdentifier: .stepCount)!
    }

    /// Whether this *device* has already shown the HealthKit permission
    /// prompt. Unlike weight (stored in Supabase, tied to the account),
    /// HealthKit authorization is per-install/per-device — a reinstall or
    /// a second phone needs to ask again even though the account already
    /// has a weight on file. Tracked locally since HealthKit itself
    /// deliberately doesn't expose read-permission state (see
    /// `readAccessLikelyDenied` above). `@Published` (backed by
    /// UserDefaults, not computed from it) so SwiftUI's routing in
    /// `ContentView` reacts immediately once permission is requested,
    /// rather than only after the next full view re-evaluation.
    @Published private(set) var hasRequestedOnThisDevice: Bool

    init() {
        hasRequestedOnThisDevice = UserDefaults.standard.bool(forKey: "healthKitPermissionRequested")
    }

    func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        try await healthStore.requestAuthorization(toShare: [], read: [stepCountType])
        UserDefaults.standard.set(true, forKey: hasRequestedDefaultsKey)
        hasRequestedOnThisDevice = true
    }

    /// Starts a live, foreground-only observer that re-queries today's
    /// cumulative step count whenever HealthKit reports new step data.
    func startObservingTodaySteps() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        // `TodayView.onAppear` fires on every tab return, not just first
        // launch — without stopping any existing observer first, each
        // return leaked another `HKObserverQuery`, splitting callbacks
        // across instances and making `queryAttemptsWithNoData` slower
        // (or less reliable) to reach `maxAttemptsBeforeAssumingDenied`.
        stopObserving()
        let query = HKObserverQuery(sampleType: stepCountType, predicate: nil) { [weak self] _, completionHandler, _ in
            Task { @MainActor in
                await self?.refreshTodayStepCount()
                completionHandler()
            }
        }
        observerQuery = query
        healthStore.execute(query)
        Task { await refreshTodayStepCount() }
    }

    func stopObserving() {
        if let observerQuery {
            healthStore.stop(observerQuery)
        }
        observerQuery = nil
    }

    private func refreshTodayStepCount() async {
        let now = Date()
        let startOfDay = Calendar.current.startOfDay(for: now)
        let predicate = HKQuery.predicateForSamples(withStart: startOfDay, end: now, options: .strictStartDate)

        let statistics: HKStatistics? = await withCheckedContinuation { continuation in
            let query = HKStatisticsQuery(quantityType: stepCountType, quantitySamplePredicate: predicate, options: .cumulativeSum) { _, result, _ in
                continuation.resume(returning: result)
            }
            healthStore.execute(query)
        }

        if let sum = statistics?.sumQuantity() {
            todayStepCount = Int(sum.doubleValue(for: .count()))
            queryAttemptsWithNoData = 0
            readAccessLikelyDenied = false
        } else {
            queryAttemptsWithNoData += 1
            if queryAttemptsWithNoData >= maxAttemptsBeforeAssumingDenied {
                readAccessLikelyDenied = true
            }
        }
    }
}
