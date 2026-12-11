import SwiftUI

struct IPodMusicFileAuditSheet: View {
    let mount: URL
    let watcher: VolumeWatcher
    @Environment(\.dismiss) private var dismiss
    @State private var result: IPodMusicFileAudit?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Check Synced Files")
                .font(.title2.bold())
            Text("Compares the current iPod database with the files on the device. This check is read-only.")
                .foregroundStyle(.secondary)
            if watcher.connectedIPod != mount {
                Label("The iPod disconnected. Reconnect it to run a new check.", systemImage: "exclamationmark.triangle")
            } else if let error {
                Label(error, systemImage: "exclamationmark.triangle")
            } else if let result {
                if !result.issues.isEmpty {
                    Label("Check incomplete. Some results could not be verified.", systemImage: "exclamationmark.triangle")
                }
                if result.issues.isEmpty && result.missing.isEmpty && result.unreferenced.isEmpty {
                    Label("The database and music files match.", systemImage: "checkmark.circle")
                } else {
                    List {
                        if result.issues.isEmpty || !result.missing.isEmpty {
                            findings("Missing files", result.missing)
                        }
                        if result.issues.isEmpty {
                            findings("Files without a database entry", result.unreferenced)
                        } else {
                            findings("Scan issues", result.issues)
                        }
                    }
                    .frame(minHeight: 220)
                }
            } else {
                ProgressView("Checking files…")
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 580)
        .task {
            do {
                result = try await IPodDevice(mountpoint: mount).auditMusicFiles()
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func findings(_ title: String, _ entries: [String]) -> some View {
        Section("\(title) (\(entries.count))") {
            ForEach(entries.indices, id: \.self) { index in
                Text(entries[index]).textSelection(.enabled)
            }
        }
    }
}
