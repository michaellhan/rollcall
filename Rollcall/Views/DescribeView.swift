import SwiftUI

/// API key, model choice, cost and progress for describing photos with Claude.
struct DescribeView: View {
    @Environment(AppModel.self) private var model
    @State private var keyField = ""
    @State private var pasteError: String?
    @State private var confirmingAll = false
    @State private var confirmingBatch = false
    @State private var recent: [(DayPhoto, String)] = []
    @State private var selected: DayPhoto?

    var body: some View {
        @Bindable var model = model
        Form {
            keySection
            Section {
                Picker("Model", selection: $model.captionModel) {
                    ForEach(CaptionModel.allCases) { m in
                        VStack(alignment: .leading) {
                            Text(m.name)
                            Text("\(dollars(model.costPerPhoto(m).cost * 1000)) per 1,000 photos")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(m)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(model.describing)
            } header: {
                Text("Model")
            } footer: {
                Text("Per-photo prices are estimates until a few photos are described with that model; then they use what was actually spent. Photos are shrunk to 768 pixels before sending.")
            }
            progressSection
            actionSection
            if !recent.isEmpty {
                Section("Latest descriptions") {
                    ForEach(recent, id: \.0.id) { photo, caption in
                        HStack(alignment: .top, spacing: 12) {
                            PhotoThumb(photo: photo)
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Text(caption).font(.subheadline)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { selected = photo }
                    }
                }
            }
        }
        .navigationTitle("Describe photos")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.captionStats) {
            recent = (try? await model.db?.recentCaptions(limit: 8)) ?? []
        }
        .fullScreenCover(item: $selected) { photo in
            PhotoViewer(photo: photo, place: photo.placeKey.flatMap { model.places[$0] })
        }
        .confirmationDialog("Describe every photo?", isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Describe \(remaining.formatted()) photos") { model.startDescribing() }
        } message: {
            Text("About \(dollars(estimate)) with \(model.captionModel.name), charged to your Anthropic account. Keep the app open and the phone plugged in; you can pause any time.")
        }
        .confirmationDialog("Send overnight?", isPresented: $confirmingBatch, titleVisibility: .visible) {
            Button("Send \(remaining.formatted()) photos") { model.submitBatches() }
        } message: {
            Text("About \(dollars(estimate / 2)) with \(model.captionModel.name), half the live price. Keep the app open while it uploads (about 100 KB per photo, so use Wi-Fi). Anthropic finishes within 24 hours, usually within one; open Rollcall afterwards to collect the results.")
        }
    }

    private var remaining: Int { model.captionStats?.cameraRemaining ?? 0 }
    private var estimate: Double { Double(remaining) * model.costPerPhoto(model.captionModel).cost }

    @ViewBuilder private var keySection: some View {
        Section {
            if model.hasAPIKey {
                if model.hasSavedKey {
                    LabeledContent("Anthropic API key", value: "Saved")
                    Button("Remove key", role: .destructive) { model.saveAPIKey(nil) }
                        .disabled(model.describing)
                } else {
                    LabeledContent("Anthropic API key", value: "Built in for testing")
                    pasteKeyButton
                }
            } else {
                pasteKeyButton
                SecureField("Paste your API key", text: $keyField)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Save key") {
                    model.saveAPIKey(keyField)
                    keyField = ""
                }
                .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("Claude")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let pasteError { Text(pasteError).foregroundStyle(.red) }
                Text("Copy your key from console.anthropic.com, then tap Paste. It's kept in this phone's Keychain and only sent to Anthropic.")
            }
        }
    }

    /// Saves the key on the clipboard in one tap. PasteButton reads the clipboard
    /// without iOS's "Allow Paste" prompt, because the tap itself is the permission.
    private var pasteKeyButton: some View {
        PasteButton(payloadType: String.self) { strings in
            let key = (strings.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in
                if key.hasPrefix("sk-ant-") && !key.contains(where: \.isWhitespace) {
                    model.saveAPIKey(key)
                    pasteError = nil
                } else {
                    pasteError = "The clipboard doesn't hold an Anthropic key (they start with sk-ant-)."
                }
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(model.describing)
    }

    @ViewBuilder private var progressSection: some View {
        if let s = model.captionStats {
            Section("Progress") {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Photos described", value: "\(s.cameraDone.formatted()) of \(s.cameraTotal.formatted())")
                    ProgressView(value: Double(s.cameraDone), total: Double(max(s.cameraTotal, 1)))
                }
                LabeledContent("Left to describe") {
                    Text(remaining == 0 ? "None" : "\(remaining.formatted()) · about \(dollars(estimate))")
                }
                LabeledContent("Spent so far", value: dollars(model.totalSpent))
                ForEach(model.usage.values.sorted { $0.model < $1.model }, id: \.model) { u in
                    LabeledContent(u.label) {
                        Text(u.kind == "chat" ? dollars(u.cost) : "\(u.requests.formatted()) photos · \(dollars(u.cost))")
                    }
                    .font(.footnote)
                }
                if s.foodWithLocation > 0 {
                    LabeledContent("Food photos with a restaurant nearby") {
                        HStack(spacing: 6) {
                            if model.findingRestaurants { ProgressView().controlSize(.small) }
                            Text("\(s.foodWithRestaurant.formatted()) of \(s.foodWithLocation.formatted())")
                        }
                    }
                }
                if s.cameraFailed > 0 {
                    LabeledContent("Couldn't describe", value: s.cameraFailed.formatted())
                }
                LabeledContent("Screenshot text read") {
                    HStack(spacing: 6) {
                        if model.readingScreenshots && s.screenshotDone < s.screenshotTotal {
                            ProgressView().controlSize(.small)
                        }
                        Text("\(s.screenshotDone.formatted()) of \(s.screenshotTotal.formatted())")
                    }
                }
            }
        }
    }

    @ViewBuilder private var actionSection: some View {
        Section {
            if model.describing {
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        let p = model.describeProgress
                        Text("Describing… \(p.described.formatted()) done this run")
                        if let waiting = model.describeWaiting {
                            Text(waiting).font(.caption).foregroundStyle(.orange)
                        } else if let last = p.lastCaption {
                            Text(last).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                Button("Pause") { model.pauseDescribing() }
            } else {
                Button("Try 5 photos") { model.startDescribing(limit: 5) }
                    .disabled(!model.hasAPIKey || remaining == 0 || model.batchWorking)
                Button("Describe all \(remaining.formatted()) photos now") { confirmingAll = true }
                    .disabled(!model.hasAPIKey || remaining == 0 || model.batchWorking)
            }
            if let error = model.describeError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } footer: {
            Text("Newest photos go first. Screenshots are read on the phone for free instead.")
        }
        batchSection
    }

    @ViewBuilder private var batchSection: some View {
        Section {
            if let status = model.batchStatus {
                HStack(spacing: 10) {
                    if model.batchWorking { ProgressView() }
                    Text(status)
                }
            }
            ForEach(model.batches) { batch in
                LabeledContent("\(batch.count.formatted()) photos, sent \(batch.createdAt.formatted(.relative(presentation: .named)))") {
                    Text(batch.status)
                }
            }
            if model.batchWorking {
                Button("Stop") { model.cancelBatchUpload() }
            } else {
                Button("Send \(remaining.formatted()) photos overnight") { confirmingBatch = true }
                    .disabled(!model.hasAPIKey || remaining == 0 || model.describing)
                if !model.batches.isEmpty {
                    Button("Check for results") { model.collectBatches() }
                }
            }
            if let error = model.batchError {
                Text(error).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Overnight, half price")
        } footer: {
            Text("Sends photos through Anthropic's batch service at 50% off. Results come back within 24 hours and are collected whenever you open the app.")
        }
    }
}

func dollars(_ amount: Double) -> String {
    amount.formatted(.currency(code: "USD").precision(.fractionLength(amount < 10 ? 2 : 0)))
}
