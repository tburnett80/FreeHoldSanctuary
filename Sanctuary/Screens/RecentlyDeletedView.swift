import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// What was deleted from the server and can still be recovered. Errors are shown by the screen underneath.
struct RecentlyDeletedView: View {
    let model: PhotoLibraryModel
    @State private var erasing: BackedUpItem?
    @State private var asksToEmpty = false

    var body: some View {
        List(model.deleted) { item in
            ItemRow(item: item)
                .swipeActions {
                    Button("Delete now") { erasing = item }
                        .tint(.red)
                    Button("Recover") {
                        Task { await model.recover(item) }
                    }
                }
                // On the row itself, so it points at the right one.
                .confirmationDialog("Delete for good?", isPresented: asksToErase(item), titleVisibility: .visible) {
                    Button("Delete for good", role: .destructive) {
                        Task { await model.erase(item) }
                    }
                } message: {
                    Text("This cannot be undone.")
                }
        }
        .overlay {
            if model.deleted.isEmpty {
                ContentUnavailableView("Nothing deleted", systemImage: "trash")
            }
        }
        .navigationTitle("Recently deleted")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Empty") { asksToEmpty = true }
                    .disabled(model.deleted.isEmpty)
            }
        }
        .refreshable { await model.loadDeleted() }
        .task { await model.loadDeleted() }
        .confirmationDialog("Delete everything here for good?", isPresented: $asksToEmpty, titleVisibility: .visible) {
            Button("Delete all for good", role: .destructive) {
                Task { await model.emptyDeleted() }
            }
        } message: {
            Text("This cannot be undone.")
        }
    }

    private func asksToErase(_ item: BackedUpItem) -> Binding<Bool> {
        Binding(get: { erasing?.id == item.id }, set: { if !$0 { erasing = nil } })
    }
}
