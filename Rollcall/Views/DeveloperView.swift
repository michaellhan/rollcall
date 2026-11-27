import SwiftUI

/// The hidden developer menu: the API key, describing, overnight batches, the Ask model and spending.
/// None of this is shown to everyday users. Long-press "Rollcall" on Home to open it.
struct DeveloperView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var keyField = ""
    @State private var pasteError: String?
    @State private var confirmingAll = false
    @State private var confirmingBatch = false
    @State private var recent: [(DayPhoto, String)] = []

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if let s = model.captionStats {
                    LabeledContent("Described", value: "\(s.cameraDone.formatted()) of \(s.cameraTotal.formatted())")
                    ProgressView(value: Double(s.cameraDone), total: Double(max(s.cameraTotal, 1)))
                }
                Toggle("Describe new photos automatically", isOn: $model.autoDescribe)
                if model.describing {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Describing… \(model.describeProgress.described.formatted()) this run")
                        if let waiting = model.describeWaiting {
                            Text(waiting).font(.footnote).foregroundStyle(Theme.warning)
                        } else if let last = model.describeProgress.lastCaption {
                            Text(last).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                    Button("Pause") { model.pauseDescribing() }
                } else {
                    Button("Describe all \(remaining.formatted()) now") { confirmingAll = true }
                        .disabled(!model.hasAPIKey || remaining == 0 || model.batchWorking)
                    Button("Try 5 photos") { model.startDescribing(limit: 5) }
                        .disabled(!model.hasAPIKey || remaining == 0 || model.batchWorking)
                }
                if let error = model.describeError {
                    Text(error).font(.footnote).foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Describing (\(model.captionModel.name))")
            } footer: {
                Text("Newest photos go first. Screenshots are read on the phone for free instead.")
            }

            if !recent.isEmpty {
                Section("Latest descriptions") {
                    ForEach(recent, id: \.0.id) { photo, caption in
                        HStack(alignment: .top, spacing: 12) {
                            PhotoImage(photo: photo, pixels: 160)
                                .frame(width: 48, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(caption).font(.footnote)
                        }
                    }
                }
            }

            Section {
                if let status = model.batchStatus {
                    HStack(spacing: 10) {
                        if model.batchWorking { ProgressView() }
                        Text(status)
                    }
                }
                ForEach(model.batches) { batch in
                    LabeledContent("\(batch.count.formatted()) photos, \(batch.createdAt.formatted(.relative(presentation: .named)))",
                                   value: batch.status)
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
                    Text(error).font(.footnote).foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Overnight batches")
            } footer: {
                Text("Half price through Anthropic's batch service. Results come back within 24 hours and are collected when the app opens.")
            }

            Section("Ask and stories") {
                Picker("Model", selection: $model.chatModel) {
                    ForEach(CaptionModel.allCases) { Text($0.name).tag($0) }
                }
            }

            Section("Spending") {
                LabeledContent("Left to describe",
                               value: remaining == 0 ? "None" : "\(remaining.formatted()), about \(dollars(estimate))")
                LabeledContent("Spent so far", value: dollars(model.totalSpent))
                ForEach(model.usage.values.sorted { $0.model < $1.model }, id: \.model) { u in
                    LabeledContent(u.label, value: u.kind == "chat" ? dollars(u.cost)
                                   : "\(u.requests.formatted()) photos, \(dollars(u.cost))")
                }
                if let s = model.captionStats {
                    LabeledContent("Screenshot text read", value: "\(s.screenshotDone.formatted()) of \(s.screenshotTotal.formatted())")
                    if s.foodWithLocation > 0 {
                        LabeledContent("Food photos with a restaurant",
                                       value: "\(s.foodWithRestaurant.formatted()) of \(s.foodWithLocation.formatted())")
                    }
                    if s.cameraFailed > 0 { LabeledContent("Couldn't describe", value: s.cameraFailed.formatted()) }
                }
            }

            Section {
                if model.hasSavedKey {
                    Button("Remove saved key", role: .destructive) { model.saveAPIKey(nil) }
                        .disabled(model.describing)
                } else {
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
                    .disabled(model.describing)
                    HStack {
                        SecureField("Or paste it here", text: $keyField)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save") {
                            model.saveAPIKey(keyField)
                            keyField = ""
                        }
                        .disabled(keyField.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let pasteError {
                    Text(pasteError).font(.footnote).foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Claude API key")
            } footer: {
                Text(model.hasAPIKey ? (model.hasSavedKey ? "A key is saved in the Keychain." : "Using the key built in for testing.")
                     : "No key yet. Copy one from console.anthropic.com and tap Paste.")
            }
        }
        .scrollContentBackground(.hidden)
        .paper()
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .task(id: model.captionStats) {
            recent = (try? await model.db?.recentCaptions(limit: 6)) ?? []
        }
        .confirmationDialog("Describe every photo?", isPresented: $confirmingAll, titleVisibility: .visible) {
            Button("Describe \(remaining.formatted()) photos") { model.startDescribing() }
        } message: {
            Text("About \(dollars(estimate)) with \(model.captionModel.name). Keep the app open; you can pause any time.")
        }
        .confirmationDialog("Send overnight?", isPresented: $confirmingBatch, titleVisibility: .visible) {
            Button("Send \(remaining.formatted()) photos") { model.submitBatches() }
        } message: {
            Text("About \(dollars(estimate / 2)), half the live price. Keep the app open while it uploads (about 100 KB per photo, so use Wi-Fi).")
        }
    }

    private var remaining: Int { model.captionStats?.cameraRemaining ?? 0 }
    private var estimate: Double { Double(remaining) * model.costPerPhoto(model.captionModel).cost }
}

func dollars(_ amount: Double) -> String {
    amount.formatted(.currency(code: "USD").precision(.fractionLength(amount < 10 ? 2 : 0)))
}
