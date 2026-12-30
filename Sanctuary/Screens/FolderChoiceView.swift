import SanctuaryScreenModels
import SwiftUI

/// Asks where a picked photo or video goes: its month, a folder that is there, or a new one.
struct FolderChoiceView: View {
    let choice: TransferModel.FolderChoice
    /// Nil is the month.
    let upload: (String?) -> Void
    let cancel: () -> Void

    @State private var selected: String?
    @State private var typed = ""

    var body: some View {
        NavigationStack {
            Form {
                if let problem = choice.problem {
                    Text(problem).foregroundStyle(.red)
                }
                Section {
                    row("By month (\(choice.month))", nil)
                    ForEach(choice.folders, id: \.self) { folder in
                        row(folder, folder)
                    }
                } header: {
                    Text(choice.name)
                }
                Section {
                    TextField("Such as Family/Scans", text: $typed)
                        .autocorrectionDisabled()
                } header: {
                    Text("Or a new folder")
                }
            }
            .navigationTitle("Where should it go?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        upload(typed.trimmingCharacters(in: .whitespaces).isEmpty ? selected : typed)
                    }
                }
            }
        }
    }

    private func row(_ title: String, _ folder: String?) -> some View {
        Button {
            selected = folder
            typed = ""
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if typed.isEmpty && selected == folder {
                    Image(systemName: "checkmark")
                }
            }
        }
    }
}
