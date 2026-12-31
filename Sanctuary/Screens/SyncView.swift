import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// Contacts or calendar sync: turning it on, its state, and what was deleted.
struct SyncView: View {
    @Bindable var model: SyncModel

    private var name: String { model.kind == .contacts ? "Contacts" : "Calendar" }
    private var things: String { model.kind == .contacts ? "contacts" : "events" }

    var body: some View {
        List {
            if let preview = model.preview {
                previewSections(preview)
            } else if model.isOn {
                onSections
            } else {
                Section {
                    Button("Turn on") { Task { await model.prepare() } }
                } footer: {
                    Text(
                        "Keeps your \(things) the same on all your devices. A change or delete on one of them happens "
                            + "on the others. Deleted \(things) can be brought back here."
                            + (model.kind == .contacts ? " Notes on contacts are not included." : ""))
                }
            }
            if let message = model.message {
                Section { Text(message).foregroundStyle(.red) }
            }
            if model.isWorking {
                Section { ProgressView("Comparing with the server…") }
            }
        }
        .disabled(model.isWorking)
        .navigationTitle(name)
        .task { await model.sync() }
    }

    @ViewBuilder private func previewSections(_ preview: SyncPreview) -> some View {
        Section("What turning on does") {
            LabeledContent("Added to this iPhone", value: "\(preview.toDevice)")
            LabeledContent("Added to the server", value: "\(preview.toServer)")
            LabeledContent("The same on both", value: "\(preview.identical)")
            if preview.refused > 0 {
                Text(refusal(preview.refused))
            }
        }
        if !preview.nearMatches.isEmpty {
            Section {
                ForEach(preview.nearMatches) { match in
                    Toggle(
                        isOn: Binding(
                            get: { model.merging.contains(match.id) },
                            set: { isOn in
                                if isOn { model.merging.insert(match.id) } else { model.merging.remove(match.id) }
                            })
                    ) {
                        VStack(alignment: .leading) {
                            Text("This iPhone: \(match.local.title)")
                            Text(match.local.detail).font(.caption).foregroundStyle(.secondary)
                            Text("Server: \(match.server.title)")
                            Text(match.server.detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Maybe the same")
            } footer: {
                Text("Switch on those that are one and the same, to merge them. The others are both kept.")
            }
        }
        Section {
            Button("Start syncing") { Task { await model.turnOn() } }
            Button("Cancel", role: .cancel) { model.cancel() }
        }
    }

    private func refusal(_ count: Int) -> String {
        "\(count) on the server were not made with your key, so they were left alone. Nothing on this iPhone was "
            + "changed for them. Tell whoever runs the server."
    }

    @ViewBuilder private var onSections: some View {
        Section {
            Button("Sync now") { Task { await model.sync() } }
        } footer: {
            if let result = model.result {
                Text(
                    "\(result.received) changed on this iPhone, \(result.sent) on the server"
                        + (result.failed > 0 ? ", \(result.failed) could not be synced." : "."))
                if result.refused > 0 {
                    Text(refusal(result.refused))
                }
            }
        }
        if let held = model.result?.heldDeletes, held > 0 {
            Section {
                Button("Delete them everywhere", role: .destructive) {
                    Task { await model.sync(allowingManyDeletes: true) }
                }
            } footer: {
                Text(
                    "\(held) \(things) are gone from this iPhone. They stay on the server and your other devices unless "
                        + "you say otherwise.")
            }
        }
        Section("Recently deleted") {
            ForEach(model.deleted) { record in
                HStack {
                    VStack(alignment: .leading) {
                        Text(record.summary.title)
                        Text(record.summary.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Restore") { Task { await model.restore(record) } }
                        .buttonStyle(.borderless)
                }
            }
            Button(model.deleted.isEmpty ? "Show" : "Refresh") { Task { await model.loadDeleted() } }
        }
        Section {
            Button("Turn off", role: .destructive) { model.turnOff() }
        } footer: {
            Text("Nothing is removed from this iPhone or the server.")
        }
    }
}
