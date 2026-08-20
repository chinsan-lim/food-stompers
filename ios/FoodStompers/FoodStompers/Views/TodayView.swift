// ios/FoodStompers/FoodStompers/Views/TodayView.swift
import SwiftUI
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
                .accessibilityHint("double-tap to switch between steps needed and percentage")
                .onTapGesture { viewModel.toggleDisplay() }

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
    }

    private var heroNumber: some View {
        Group {
            switch viewModel.display(realStepsWalked: healthKitService.todayStepCount ?? 0) {
            case .percentage(let value):
                Text("\(Int(value))%")
            case .rawSteps(let value):
                Text("\(value)")
            }
        }
        .font(.system(size: 48, weight: .bold))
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
