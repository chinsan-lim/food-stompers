// ios/FoodStompers/FoodStompers/Views/TodayView.swift
import SwiftUI
import UIKit
import FoodStompersCore

struct TodayView: View {
    @EnvironmentObject var authService: AuthService
    @EnvironmentObject var healthKitService: HealthKitService
    @ObservedObject var viewModel: TodayViewModel
    @State private var showingManualEntry = false
    @State private var searchDebounceTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 16) {
            if let loadErrorMessage = viewModel.loadErrorMessage {
                Text(loadErrorMessage).font(.caption).foregroundStyle(.red)
            }

            heroNumber
                // Without Health data the hero number is just "steps
                // needed" — there is no second face to flip to, so drop the
                // affordance and the hint rather than offering a tap that
                // does nothing visible.
                .accessibilityHint(healthAccessLikelyDenied
                    ? "steps needed today"
                    : "double-tap to switch between steps needed and percentage")
                .onTapGesture {
                    guard !healthAccessLikelyDenied else { return }
                    viewModel.toggleDisplay()
                }

            if healthAccessLikelyDenied {
                healthAccessNotice
            }

            if let evenMarkMessage = viewModel.evenMarkMessage {
                Text(evenMarkMessage).font(.caption).padding(6).background(.thinMaterial, in: Capsule())
            }

            searchSection

            if viewModel.todaysEntries.isEmpty {
                Text("Nothing logged yet — search for something you ate or drank.")
                    .foregroundStyle(.secondary)
            } else {
                List(viewModel.todaysEntries) { entry in
                    HStack {
                        Text(entry.foodName)
                        if entry.source == .manual {
                            Text("manual").font(.caption2).foregroundStyle(.secondary)
                        }
                        if entry.syncState == .pending {
                            Text("pending sync").font(.caption2).foregroundStyle(.orange)
                        } else if entry.syncState == .failed {
                            Text("sync failed").font(.caption2).foregroundStyle(.red)
                        }
                        Spacer()
                        Text("\(entry.stepsCalculated) steps")
                    }
                }
            }
        }
        .padding()
        .onAppear { healthKitService.startObservingTodaySteps() }
        .task {
            // Today's log lives in Postgres, not just in memory — seed the
            // outbox from it so the daily total survives a relaunch, then
            // give any previously-failed sync one more attempt.
            await viewModel.loadRecentEntries()
            await viewModel.retryFailedEntries()
        }
        .onChange(of: healthKitService.todayStepCount) { _, newValue in
            viewModel.updateRealSteps(newValue ?? 0)
        }
        .onChange(of: authService.sessionExpired) { wasExpired, isExpired in
            // Only the *true → false* edge is a successful re-auth. The
            // `.task` above runs once per view identity and never re-fires
            // when the expired-session cover dismisses (this same
            // `TodayView`/`TodayViewModel` stays mounted the whole time by
            // design — see `ContentView.routedUserId`), so without this the
            // outbox's failed/pending entries and a stale load error would
            // just sit there until the user logs something new, relaunches,
            // or finds the Settings Retry button.
            guard wasExpired && !isExpired else { return }
            viewModel.loadErrorMessage = nil
            Task {
                // Reload first (force: true, since a prior successful load
                // this launch would otherwise short-circuit) to pick up
                // anything that synced elsewhere while this session was
                // down, then retry whatever's still failed locally.
                await viewModel.loadRecentEntries(force: true)
                await viewModel.retryFailedEntries()
            }
        }
    }

    /// Heuristic, not a definitive flag — iOS never reports read denial
    /// directly (see `HealthKitService.readAccessLikelyDenied`), so this
    /// only ever degrades the UI, never blocks logging food.
    private var healthAccessLikelyDenied: Bool {
        healthKitService.readAccessLikelyDenied
    }

    private var heroNumber: some View {
        Group {
            switch viewModel.display(
                realStepsWalked: healthKitService.todayStepCount ?? 0,
                // With no step data, `realStepsWalked` is a stand-in zero,
                // not a measurement — a percentage of it would read as a
                // confident "0% of the way there" rather than "we can't
                // tell". Pin the hero to raw steps needed instead.
                allowPercentage: !healthAccessLikelyDenied
            ) {
            case .percentage(let value):
                Text("\(Int(value))%")
            case .rawSteps(let value):
                Text("\(value)")
            }
        }
        .font(.system(size: 48, weight: .bold))
    }

    /// The consumer for `HealthKitService.readAccessLikelyDenied`: explains
    /// why progress and the even mark are unavailable and offers the only
    /// route to fixing it. iOS gives no API to re-prompt for a HealthKit
    /// permission once answered, so deep-linking into Settings is the only
    /// actionable next step available.
    private var healthAccessNotice: some View {
        VStack(spacing: 4) {
            Text("Enable Health access in Settings to see your progress — until then this stays a plain steps-needed count, and the even mark can't be awarded.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Open Settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            .font(.caption)
        }
    }

    private var searchSection: some View {
        VStack {
            TextField("Log food or drink", text: $viewModel.searchQuery)
                .textFieldStyle(.roundedBorder)
                .onChange(of: viewModel.searchQuery) { _, _ in
                    searchDebounceTask?.cancel()
                    searchDebounceTask = Task {
                        try? await Task.sleep(for: .milliseconds(300))
                        guard !Task.isCancelled else { return }
                        await viewModel.search()
                    }
                }

            if let error = viewModel.searchErrorMessage {
                Text(error).foregroundStyle(.red)
            }

            ForEach(viewModel.searchResults) { result in
                Button("\(result.food_name) — \(Int(result.calories)) cal") {
                    viewModel.logFoundItem(result)
                    viewModel.searchQuery = ""
                    viewModel.searchResults = []
                }
            }

            if !viewModel.searchQuery.isEmpty && viewModel.searchResults.isEmpty && viewModel.searchErrorMessage == nil {
                Button("Can't find it? Enter it yourself") { showingManualEntry = true }
            }
        }
        .sheet(isPresented: $showingManualEntry) {
            ManualEntryView { foodName, calories in
                viewModel.logManualEntry(foodName: foodName, calories: calories)
                showingManualEntry = false
            }
        }
    }
}

struct ManualEntryView: View {
    @State private var foodName = ""
    @State private var caloriesInput = ""
    let onSave: (String, Double) -> Void

    var body: some View {
        Form {
            TextField("Food name", text: $foodName)
            TextField("Calories", text: $caloriesInput).keyboardType(.numberPad)
            Button("Save") {
                guard let calories = Double(caloriesInput), calories > 0, calories < 20000, !foodName.isEmpty else { return }
                onSave(foodName, calories)
            }
        }
    }
}
