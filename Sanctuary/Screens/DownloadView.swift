import SanctuaryCore
import SanctuaryScreenModels
import SwiftUI

struct DownloadView: View {
    let download: TransferModel.Download
    @Environment(\.dismiss) private var dismiss

    private var files: [RemoteFile] { download.items.flatMap(\.files) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text("Identical to what you backed up")
                    .font(.headline)
                Text(
                    "\(files.count > 4 ? "\(files.count) files" : files.map(\.name).joined(separator: ", "))\n"
                        + sizeText(files.reduce(0) { $0 + $1.sizeBytes }))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                ShareLink(items: download.copies) {
                    Text("Save or share")
                }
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
