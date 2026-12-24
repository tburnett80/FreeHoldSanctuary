import SanctuaryScreenModels
import SwiftUI

struct DownloadView: View {
    let download: FilesModel.Download
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text("Identical to the file you backed up")
                    .font(.headline)
                Text("\(download.file.name)\n\(sizeText(download.file.sizeBytes))")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ShareLink("Save or share", item: download.copy)
                    .buttonStyle(.borderedProminent)
            }
            .padding()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
