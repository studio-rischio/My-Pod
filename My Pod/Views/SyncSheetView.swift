import SwiftUI

struct SyncSheetView: View {
    @Bindable var engine: SyncEngine
    let controller: IPodController
    let onCommit: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        TransferSheetChrome(
            title: "Sync to iPod",
            stage: stage,
            subtitle: stage == .review ? "Review the changes before syncing." : nil
        ) {
            stateBadge
        } content: {
            content
        } footer: {
            footer
        }
    }

    private var stage: TransferSheetStage {
        switch engine.state {
        case .idle, .planning: .planning
        case .planned: .review
        case .running: .running
        case .finished: .finished
        case .failed: .failed
        }
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch engine.state {
        case .idle:
            EmptyView()
        case .planning:
            TransferStatusBadge(title: "Planning…", systemImage: "clock", tint: .secondary, busy: true)
        case .planned:
            TransferStatusBadge(title: "Ready", systemImage: "checkmark.circle")
        case .running:
            TransferStatusBadge(
                title: engine.isCancelling ? "Cancelling…" : "In progress",
                systemImage: "arrow.triangle.2.circlepath",
                tint: engine.isCancelling ? .orange : .accentColor,
                busy: true
            )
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
        switch engine.state {
        case .idle, .planning:
            VStack(alignment: .leading, spacing: 12) {
                PodDetailHeading(title: "Computing what needs to change…", systemImage: "list.bullet.clipboard")
                ProgressView().progressViewStyle(.linear)
            }
            .podDetailCard()
        case .planned(let plan):
            planView(plan)
        case .running(let progress):
            runningView(progress)
        case .finished(let outcome):
            finishedView(outcome)
        case .failed(let msg):
            failedView(msg)
        }
    }

    private func planView(_ plan: SyncPlan) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !plan.hasWork {
                TransferResultHeading(title: "iPod is already in sync.", systemImage: "checkmark.seal.fill", tint: .green)
                    .podDetailCard(inset: 12)
            }

            VStack(alignment: .leading, spacing: 8) {
                PodDetailHeading(title: "Music Changes", systemImage: "music.note")
                TransferMetrics {
                    TransferMetric(title: "Add", count: plan.toAddCount, systemImage: "plus", tint: .accentColor, bytes: plan.addedBytes)
                    TransferMetric(title: "Remove", count: plan.toRemoveCount, systemImage: "minus", tint: .red, bytes: plan.removedBytes)
                    TransferMetric(title: "Unchanged", count: plan.unchangedCount, systemImage: "equal", tint: .secondary)
                    TransferMetric(
                        title: "Convert to \(engine.conversionService.ceiling.codec == .alac ? "ALAC" : "AAC")",
                        count: plan.pendingConversion.count,
                        systemImage: "waveform",
                        tint: .orange
                    )
                    if !plan.genreUpdates.isEmpty {
                        TransferMetric(title: "Fill missing genres", count: plan.genreUpdates.count, systemImage: "tag", tint: .orange)
                    }
                    if !plan.artworkUpdates.isEmpty {
                        TransferMetric(title: "Update cover art", count: plan.artworkUpdates.count, systemImage: "photo", tint: .orange)
                    }
                }
            }

            playlistSection(plan)

            if !plan.toRemove.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    PodDetailHeading(title: "Tracks to Remove (\(plan.toRemoveCount))", systemImage: "minus.circle", tint: .red)
                    ForEach(plan.toRemove.prefix(20), id: \.id) { track in
                        let name = "\(track.artist) — \(track.album) — \(track.title)"
                        Text(name)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(name)
                    }
                    if plan.toRemoveCount > 20 {
                        Text("…and \(plan.toRemoveCount - 20) more.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .podDetailCard()
            }
        }
    }

    /// Playlists are wiped and rewritten on every sync, so the counts alone
    /// would say nothing. List the ones whose contents actually differ from
    /// what's on the iPod now; collapse the rest into a one-line footnote.
    @ViewBuilder
    private func playlistSection(_ plan: SyncPlan) -> some View {
        let changed = plan.changedPlaylists
        let unchanged = plan.playlists(.unchanged).count

        if !changed.isEmpty || plan.playlistCount > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    PodDetailHeading(title: "Playlists", systemImage: "music.note.list")
                    Spacer(minLength: 4)
                    if !changed.isEmpty {
                        playlistCountBadge(count: plan.playlists(.added).count, kind: .added)
                        playlistCountBadge(count: plan.playlists(.modified).count, kind: .modified)
                        playlistCountBadge(count: plan.playlists(.removed).count, kind: .removed)
                    }
                }

                if changed.isEmpty {
                    Text("No playlist changes (\(plan.playlistCount) in sync).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(changed.prefix(20)) { change in
                        playlistChangeRow(change)
                    }
                    if changed.count > 20 {
                        Text("…and \(changed.count - 20) more.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if unchanged > 0 {
                        Text("\(unchanged) other playlist\(unchanged == 1 ? "" : "s") unchanged.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    // Unresolved entries are omitted when writing the playlists.
                    let unresolved = plan.playlistChanges.reduce(0) { $0 + $1.unresolvedCount }
                    if unresolved > 0 {
                        Text("\(unresolved) playlist entr\(unresolved == 1 ? "y" : "ies") skipped — not selected for sync.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .podDetailCard()
        }
    }

    @ViewBuilder
    private func playlistCountBadge(count: Int, kind: PlaylistChange.Kind) -> some View {
        if count > 0 {
            TransferStatusBadge(title: String(count), systemImage: playlistSymbol(kind), tint: playlistColor(kind))
                .accessibilityLabel("\(count) playlists \(kind.rawValue)")
        }
    }

    private func playlistChangeRow(_ change: PlaylistChange) -> some View {
        HStack(spacing: 8) {
            Image(systemName: playlistSymbol(change.kind))
                .foregroundStyle(playlistColor(change.kind))
                .font(.caption)
            Text(change.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(playlistDetail(change))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .podBrowserRow()
        .help(change.name)
    }

    private func playlistSymbol(_ kind: PlaylistChange.Kind) -> String {
        switch kind {
        case .added: "plus.circle.fill"
        case .removed: "minus.circle.fill"
        case .modified: "arrow.triangle.2.circlepath"
        case .unchanged: "equal.circle"
        }
    }

    private func playlistColor(_ kind: PlaylistChange.Kind) -> Color {
        switch kind {
        case .added: .accentColor
        case .removed: .red
        case .modified: .orange
        case .unchanged: .secondary
        }
    }

    /// Right-hand column: what the playlist ends up as, and how it got there.
    private func playlistDetail(_ change: PlaylistChange) -> String {
        switch change.kind {
        case .added:
            return "new · \(change.finalCount) tracks"
        case .removed:
            return "removed · was \(change.entriesRemoved) tracks"
        case .modified:
            var parts: [String] = []
            if change.entriesAdded > 0 { parts.append("+\(change.entriesAdded)") }
            if change.entriesRemoved > 0 { parts.append("−\(change.entriesRemoved)") }
            return "\(parts.joined(separator: " ")) · \(change.finalCount) tracks"
        case .unchanged:
            return "\(change.finalCount) tracks"
        }
    }

    private func runningView(_ progress: SyncProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            PodDetailHeading(title: phaseLabel(progress.phase), systemImage: "arrow.triangle.2.circlepath")

            let showsBar = progress.total > 0
                && (progress.phase == .converting
                    || progress.phase == .removing
                    || progress.phase == .adding
                    || progress.phase == .artwork
                    || progress.phase == .playlists)

            if showsBar {
                ProgressView(value: Double(progress.completed), total: Double(progress.total))
                HStack {
                    Text("\(progress.completed) of \(progress.total)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    // ETA ticks once a second from a TimelineView so the
                    // estimate refreshes between completed-track updates.
                    if let started = progress.phaseStartedAt {
                        TimelineView(.periodic(from: .now, by: 1)) { ctx in
                            Text(etaLabel(now: ctx.date,
                                          completed: progress.completed,
                                          total: progress.total,
                                          startedAt: started))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
            } else {
                ProgressView().progressViewStyle(.linear)
            }

            if let detail = progress.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if progress.phase == .saving {
                Text("Writing iTunesDB and rendering artwork thumbnails…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if engine.isCancelling {
                Text("Stopping after the current track. Partial progress will be saved.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .podDetailCard()
    }

    /// Linear ETA: elapsed / completed gives seconds-per-track, multiply by
    /// remaining. Empty string when we don't have enough data yet.
    private func etaLabel(now: Date, completed: Int, total: Int, startedAt: Date) -> String {
        guard completed > 0, total > completed else { return "" }
        let elapsed = now.timeIntervalSince(startedAt)
        let perItem = elapsed / Double(completed)
        let remaining = max(0, perItem * Double(total - completed))
        return "~\(formatDuration(remaining)) remaining"
    }

    private func finishedView(_ outcome: SyncOutcome) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TransferResultHeading(
                title: outcome.cancelled ? "Sync cancelled" : "Sync complete",
                systemImage: outcome.cancelled ? "xmark.circle.fill" : "checkmark.seal.fill",
                tint: outcome.cancelled ? .orange : .green
            )

            TransferMetrics {
                TransferMetric(title: "Added", count: outcome.added, systemImage: "plus", tint: .accentColor)
                TransferMetric(title: "Removed", count: outcome.removed, systemImage: "minus", tint: .red)
                TransferMetric(title: "Skipped (unchanged)", count: outcome.skipped, systemImage: "equal", tint: .secondary)
                if outcome.failed > 0 {
                    TransferMetric(title: "Failed", count: outcome.failed, systemImage: "exclamationmark.triangle", tint: .orange)
                }
                if outcome.convertedFailures > 0 {
                    TransferMetric(title: "Conversion failures", count: outcome.convertedFailures, systemImage: "waveform", tint: .orange)
                }
                if outcome.genresUpdated > 0 {
                    TransferMetric(title: "Genres updated", count: outcome.genresUpdated, systemImage: "tag", tint: .orange)
                }
                if outcome.artworkUpdated > 0 {
                    TransferMetric(title: "Cover art updated", count: outcome.artworkUpdated, systemImage: "photo", tint: .orange)
                }
                if outcome.playlistsAdded > 0 {
                    TransferMetric(title: "Playlists added", count: outcome.playlistsAdded, systemImage: "music.note.list", tint: .accentColor)
                }
                if outcome.playlistsUpdated > 0 {
                    TransferMetric(title: "Playlists updated", count: outcome.playlistsUpdated, systemImage: "music.note.list", tint: .orange)
                }
                if outcome.playlistsRemoved > 0 {
                    TransferMetric(title: "Playlists removed", count: outcome.playlistsRemoved, systemImage: "music.note.list", tint: .red)
                }
            }

            if !outcome.cancelled, let notice = controller.rockWheelNotice {
                Label(notice, systemImage: "tag")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Label("\(outcome.totalOnDevice) tracks now on the iPod.", systemImage: "ipod")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func failedView(_ msg: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            TransferResultHeading(title: "Sync failed", systemImage: "exclamationmark.triangle.fill", tint: .orange)
            Text(msg)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .podDetailCard()
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer()
            switch engine.state {
            case .idle, .planning:
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .podCapsuleButton()
            case .planned(let plan):
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .podCapsuleButton()
                Button(plan.hasWork ? "Sync" : "Sync Anyway") { onCommit() }
                    .keyboardShortcut(.defaultAction)
                    .podCapsuleButton(prominent: true)
            case .running:
                Button(engine.isCancelling ? "Cancelling…" : "Cancel") {
                    engine.cancel()
                }
                .disabled(engine.isCancelling)
                .keyboardShortcut(.cancelAction)
                .podCapsuleButton()
            case .finished, .failed:
                Button("Done") { close() }
                    .keyboardShortcut(.defaultAction)
                    .podCapsuleButton(prominent: true)
            }
        }
    }

    private func close() {
        engine.reset()
        dismiss()
    }

    private func phaseLabel(_ phase: SyncProgress.Phase) -> String {
        switch phase {
        case .converting: "Converting tracks…"
        case .removing: "Removing tracks…"
        case .adding: "Copying tracks to iPod…"
        case .artwork: "Updating cover art…"
        case .playlists: "Writing playlists…"
        case .saving: "Saving database…"
        }
    }
}

private func formatDuration(_ seconds: TimeInterval) -> String {
    let s = Int(seconds.rounded())
    if s < 60 { return "\(s)s" }
    let m = s / 60
    let sec = s % 60
    if m < 60 { return "\(m)m \(sec)s" }
    let h = m / 60
    let min = m % 60
    return "\(h)h \(min)m"
}
