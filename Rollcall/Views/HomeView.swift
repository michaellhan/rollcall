import Photos
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [String] = []
    @State private var jumpDate = Date()
    @State private var showingDatePicker = false
    @State private var query = ""

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    List {
                        if model.access != .authorized { accessSection }
                        if model.access == .authorized { askSection }
                        indexSection
                        describeSection
                        if !model.days.isEmpty {
                            Section("Days") {
                                ForEach(model.days) { day in
                                    NavigationLink(value: day.id) { DayRow(day: day) }
                                }
                            }
                        }
                    }
                } else {
                    SearchResults(query: query)
                }
            }
            .searchable(text: $query, prompt: "Food, places, text in screenshots…")
            .navigationTitle("Rollcall")
            .navigationDestination(for: String.self) { value in
                switch value {
                case "describe": DescribeView()
                case "ask": AskView()
                default: DayView(day: value)
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { showingDatePicker = true } label: { Label("Go to a day", systemImage: "calendar") }
                        .disabled(model.days.isEmpty)
                }
            }
            .sheet(isPresented: $showingDatePicker) {
                DateJumpSheet(date: $jumpDate) {
                    if let day = model.nearestDay(to: jumpDate) { path = [day] }
                }
            }
            .refreshable { await model.sync() }
        }
        .task {
            await model.refreshAll()
            // Test hook: `simctl launch <device> com.mhan.rollcall -openDay 2018-03-30`
            if let day = UserDefaults.standard.string(forKey: "openDay") { path = [day] }
            // `-openDescribe 1` opens the Describe screen; `-search ramen` runs a search.
            if UserDefaults.standard.bool(forKey: "openDescribe") { path = ["describe"] }
            if UserDefaults.standard.bool(forKey: "openAsk") || UserDefaults.standard.string(forKey: "ask") != nil {
                path = ["ask"]
            }
            if let search = UserDefaults.standard.string(forKey: "search") { query = search }
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
            if phase == .active { Task { await model.refreshAll() } }
        }
    }

    private var accessSection: some View {
        Section("Photo access") {
            Text(accessText)
            if model.access == .notDetermined {
                Button("Allow access") { Task { await model.requestAccess() } }
            } else {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
        }
    }

    private var accessText: String {
        switch model.access {
        case .notDetermined: return "Rollcall needs Full Access to your photos to index them."
        case .limited: return "Only some photos are shared. Rollcall needs Full Access."
        case .denied: return "Access is off. Turn on Full Access in Settings."
        case .restricted: return "Photo access is restricted on this device."
        default: return "Full access"
        }
    }

    private var askSection: some View {
        Section {
            NavigationLink(value: "ask") {
                Label("Ask about your photos", systemImage: "bubble.left.and.text.bubble.right")
            }
        }
    }

    private var describeSection: some View {
        Section {
            NavigationLink(value: "describe") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Described")
                        Spacer()
                        if model.describing { ProgressView().controlSize(.small) }
                        if let s = model.captionStats {
                            Text("\(s.cameraDone.formatted()) of \(s.cameraTotal.formatted())")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let status = model.batchStatus {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    } else if model.describing, let last = model.describeProgress.lastCaption {
                        Text(last).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    } else if !model.hasAPIKey {
                        Text("Add a Claude API key to describe photos").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("Descriptions")
        }
    }

    private var indexSection: some View {
        Section {
            if let p = model.syncProgress {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(p.phase)… \(p.done.formatted()) of \(p.total.formatted())")
                        .font(.subheadline)
                    ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                }
            }
            if let s = model.stats {
                LabeledContent("Photos", value: s.photos.formatted())
                LabeledContent("Videos", value: s.videos.formatted())
                LabeledContent("Screenshots", value: s.screenshots.formatted())
                LabeledContent("With a location", value: s.withLocation.formatted())
                LabeledContent("Days", value: s.days.formatted())
                LabeledContent("Places named") {
                    HStack(spacing: 6) {
                        if model.naming && s.placesNamed < s.places { ProgressView().controlSize(.small) }
                        Text("\(s.placesNamed.formatted()) of \(s.places.formatted())")
                    }
                }
                if let oldest = s.oldest, let newest = s.newest {
                    LabeledContent("Spans", value: "\(oldest.formatted(.dateTime.month(.abbreviated).year())) – \(newest.formatted(.dateTime.month(.abbreviated).year()))")
                }
            }
            if let error = model.lastError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Index")
        }
    }
}

private struct DayRow: View {
    let day: DaySummary

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(day.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year()))
                if !day.cities.isEmpty {
                    Text(day.cities.joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Text(day.count.formatted())
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

private struct DateJumpSheet: View {
    @Binding var date: Date
    let go: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DatePicker("Day", selection: $date, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Go to a day")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Go") {
                            dismiss()
                            go()
                        }
                    }
                }
            Spacer()
        }
    }
}
