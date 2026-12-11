import SwiftUI

/// The manual transfer's progress panel.
///
/// Deliberately the same shell as `SyncSheetView` — same width, same
/// header/content/footer split, same state badge, same button placement. What
/// changes between library mode and manual mode is the machinery underneath;
/// the experience of committing a change to the iPod should not.
///
/// The one honest difference is that there's no plan to review. A sync has to
/// tell you what it worked out; here the queue is already on screen and you
/// built it yourself, so the first pane confirms the cost rather than
/// enumerating the contents.
struct ManualSheetView: View {
    @Bindable var store: ManualTransferStore
    let onCommit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TransferSheetChrome(
            title: "Manual Changes",
            stage: stage,
            subtitle: stage == .review ? "Review the queue before applying changes." : nil
        ) {
            stateBadge
        } content: {
            content
        } footer: {
            footer
        }
    }

    private var stage: TransferSheetStage {
        switch store.state {
        case .idle, .loading: .review
        case .adding, .removing, .artwork, .saving: .running
        case .finished: .finished
        case .failed: .failed
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch store.state {
        case .idle, .loading:
            EmptyView()
        case .adding, .removing, .artwork, .saving:
            TransferStatusBadge(title: "In progress", systemImage: "arrow.triangle.2.circlepath", busy: true)
        case .finished(let outcome):
            TransferStatusBadge(
                title: outcome.cancelled ? "Cancelled" : "Done",
                systemImage: outcome.cancelled ? "xmark.circle.fill" : "checkmark.circle.fill",
                tint: outcome.cancelled ? .orange : .green
            )
        case .failed:
            TransferStatusBadge(title: "Failed", systemImage: "exclamationmark.triangle.fill", tint: .orange)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .idle, .loading:
            queueView
        case .adding(let completed, let total, let detail):
            progressView("Adding music", completed: completed, total: total, detail: detail)
        case .removing(let completed, let total, let detail):
            progressView("Removing music", completed: completed, total: total, detail: detail)
        case .artwork(let completed, let total, let detail):
            progressView("Updating cover art", completed: completed, total: total, detail: detail)
        case .saving:
            progressView("Saving to iPod", completed: 0, total: 0, detail: "Writing the database and artwork")
        case .finished(let outcome):
            finishedView(outcome)
        case .failed(let message):
            failedView(message)
        }
    }

    // MARK: - Panes

    private var queueView: some View {
        VStack(alignment: .leading, spacing: 12) {
            PodDetailHeading(title: "Queued Changes", systemImage: "music.note")
            TransferMetrics {
                TransferMetric(title: "Add", count: newCount, systemImage: "plus", tint: .accentColor, bytes: store.pending.adding)
                TransferMetric(title: "Remove", count: store.markedForRemoval.count, systemImage: "minus", tint: .red, bytes: store.pending.removing)
                if alreadyThere > 0 {
                    TransferMetric(title: "Already on iPod", count: alreadyThere, systemImage: "equal", tint: .secondary)
                }
                if convertCount > 0 {
                    TransferMetric(title: "Convert", count: convertCount, systemImage: "waveform", tint: .orange)
                }
            }

            Label("Only the tracks you marked are removed.", systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !store.queuedTracks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    PodDetailHeading(title: "Queued Tracks (\(store.queuedTracks.count))", systemImage: "music.note.list")
                    ForEach(store.queuedTracks.prefix(20), id: \.id) { track in
                        let name = "\(track.artist) — \(track.title)"
                        Text(name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(name)
                    }
                    if store.queuedTracks.count > 20 {
                        Text("…and \(store.queuedTracks.count - 20) more")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .podDetailCard()
            }
        }
    }

    private func progressView(_ title: String, completed: Int, total: Int, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PodDetailHeading(title: title, systemImage: "arrow.triangle.2.circlepath")
            if total > 0 {
                ProgressView(value: Double(completed), total: Double(total))
                Text("\(completed) of \(total)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .podDetailCard()
    }

    private func finishedView(_ outcome: ManualTransferOutcome) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TransferResultHeading(
                title: outcome.cancelled ? "Stopped after the current track" : "Transfer complete",
                systemImage: outcome.cancelled ? "xmark.circle.fill" : "checkmark.seal.fill",
                tint: outcome.cancelled ? .orange : .green
            )

            TransferMetrics {
                TransferMetric(title: "Added", count: outcome.added, systemImage: "plus", tint: .accentColor)
                if outcome.removed > 0 {
                    TransferMetric(title: "Removed", count: outcome.removed, systemImage: "minus", tint: .red)
                }
                if outcome.skipped > 0 {
                    TransferMetric(title: "Already on iPod", count: outcome.skipped, systemImage: "equal", tint: .secondary)
                }
                if outcome.failed > 0 {
                    TransferMetric(title: "Failed", count: outcome.failed, systemImage: "exclamationmark.triangle", tint: .orange)
                }
                if outcome.artworkUpdated > 0 {
                    TransferMetric(title: "Cover art updated", count: outcome.artworkUpdated, systemImage: "photo", tint: .orange)
                }
            }
            if outcome.cancelled {
                Label(
                    "Everything transferred before you cancelled has been saved to the iPod.",
                    systemImage: "checkmark.circle"
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func failedView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TransferResultHeading(title: "Couldn't finish", systemImage: "exclamationmark.triangle.fill", tint: .orange)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .podDetailCard()
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: 8) {
            Spacer()
            switch store.state {
            case .idle, .loading:
                Button("Cancel") { dismiss() }
                    .podCapsuleButton()
                Button("Apply") { onCommit() }
                    .podCapsuleButton(prominent: true)
                    .disabled(!store.hasPendingChanges)
            case .adding, .removing, .artwork:
                Button("Cancel") { store.cancel() }
                    .podCapsuleButton()
            case .saving:
                // Never offer a way out mid-save: the iTunesDB is being written.
                Button("Cancel") { }
                    .podCapsuleButton()
                    .disabled(true)
            case .finished, .failed:
                Button("Done") { dismiss() }
                    .podCapsuleButton(prominent: true)
            }
        }
    }

    // MARK: - Arithmetic

    /// Queued tracks not already on the device — what will actually be added.
    private var newCount: Int {
        let onDevice = Set(store.deviceTracks.map { TrackKey(ipod: $0) })
        return store.queuedTracks.filter { !onDevice.contains(TrackKey(library: $0)) }.count
    }

    private var alreadyThere: Int { store.queuedTracks.count - newCount }

    private var convertCount: Int {
        let ceiling = DeviceProfileStore.shared.active.ceiling
        let onDevice = Set(store.deviceTracks.map { TrackKey(ipod: $0) })
        return store.queuedTracks.filter {
            !onDevice.contains(TrackKey(library: $0)) && $0.needsConversion(under: ceiling)
        }.count
    }
}
