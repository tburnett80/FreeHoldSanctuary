import SanctuaryCore
import SwiftUI

/// A folder or files to be moved, and where they could go.
struct Move: Identifiable {
    let title: String
    /// Where they are now.
    let start: String
    /// Empty is the top.
    let destinations: [String]
    let into: (String) -> Void

    let id = UUID()
}

/// Where to move something to.
struct MoveView: View {
    let move: Move
    let close: () -> Void
    @State private var picked: String

    init(move: Move, close: @escaping () -> Void) {
        self.move = move
        self.close = close
        _picked = State(initialValue: move.start)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("To") {
                    ForEach(move.destinations, id: \.self) { folder in
                        Button {
                            picked = folder
                        } label: {
                            HStack {
                                Text(folder.isEmpty ? "My files" : folder)
                                Spacer()
                                if folder == picked {
                                    Image(systemName: "checkmark").foregroundStyle(.tint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(folder == picked ? .isSelected : [])
                    }
                }
            }
            .navigationTitle(move.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: close)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Move") {
                        close()
                        move.into(picked)
                    }
                }
            }
        }
    }
}
