import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

/// Asks what a picked photo or video is called, and where it goes: the top, a folder that is there, or a new one.
struct FolderChoiceView: View {
    let choice: TransferModel.FolderChoice
    let upload: (_ name: String, _ folder: String) -> Void
    let cancel: () -> Void

    @State private var name: String
    @State private var selected: String
    @State private var typed = ""

    init(choice: TransferModel.FolderChoice, upload: @escaping (String, String) -> Void, cancel: @escaping () -> Void) {
        self.choice = choice
        self.upload = upload
        self.cancel = cancel
        _name = State(initialValue: choice.name)
        _selected = State(initialValue: choice.folder)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem = choice.problem {
                    Text(problem).foregroundStyle(.red)
                }
                Section {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Name")
                }
                Section {
                    row(Folders.top)
                    ForEach(choice.folders, id: \.self) { folder in
                        row(folder)
                    }
                } header: {
                    Text("Folder")
                }
                Section {
                    TextField("Such as Family/Scans", text: $typed)
                        .autocorrectionDisabled()
                } header: {
                    Text("Or a new folder")
                }
            }
            .navigationTitle("Upload")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Upload") {
                        upload(name, typed.trimmingCharacters(in: .whitespaces).isEmpty ? selected : typed)
                    }
                }
            }
        }
    }

    private func row(_ folder: String) -> some View {
        Button {
            selected = folder
            typed = ""
        } label: {
            HStack {
                Text(Folders.title(of: folder)).foregroundStyle(Color.primary)
                Spacer()
                if typed.isEmpty && selected == folder {
                    Image(systemName: "checkmark")
                }
            }
        }
    }
}
