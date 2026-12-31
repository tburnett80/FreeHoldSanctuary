import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// The contacts or events the server holds, to look through. Nothing is changed from here.
struct RecordListView: View {
    let model: SyncModel
    @State private var search = ""

    private var name: String { model.kind == .contacts ? "Contacts" : "Calendar" }

    private var found: [ListedRecord] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return (model.entries ?? []).filter {
            wanted.isEmpty || $0.summary.title.localizedCaseInsensitiveContains(wanted)
        }
    }

    var body: some View {
        List {
            if let problem = model.entriesProblem {
                Text(problem).foregroundStyle(.red)
            }
            ForEach(found) { entry in
                VStack(alignment: .leading) {
                    Text(entry.summary.title)
                    if !entry.summary.detail.isEmpty {
                        Text(entry.summary.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .overlay {
            if model.entries == nil, model.entriesProblem == nil {
                ProgressView("Loading…")
            } else if model.entries?.isEmpty == true {
                ContentUnavailableView(
                    model.kind == .contacts ? "No contacts are backed up yet" : "No calendar entries are backed up yet",
                    systemImage: model.kind == .contacts ? "person.crop.circle" : "calendar")
            } else if !search.isEmpty, found.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search by name")
        .refreshable { await model.loadEntries() }
        .task { await model.loadEntries() }
    }
}
