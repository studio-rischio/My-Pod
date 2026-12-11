import SwiftUI

struct BetaSyncPlan: Identifiable {
    let id = UUID()
    let manual: Bool
    let tracks: Int
    let playlists: Int

    var action: String { manual ? "Transfer" : "Sync" }
}

struct BetaSyncSheet: View {
    let plan: BetaSyncPlan
    let onSimulate: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var completed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: completed ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                .font(.title2.weight(.semibold))
                .foregroundStyle(completed ? Color.green : Color.accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(completed ? "Demo \(plan.action.lowercased()) complete" : "\(plan.action) to iPod")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(completed ? "Simulation complete using sample data." : "Review the planned changes for the sample iPod.")
                    .foregroundStyle(.secondary)
            }

            if !completed {
                VStack(spacing: 8) {
                    planRow("Tracks to add", count: plan.tracks)
                    if !plan.manual {
                        Divider()
                        planRow("Playlists to sync", count: plan.playlists)
                    }
                }
                .monospacedDigit()
            }

            HStack(spacing: 8) {
                Spacer()
                if !completed {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .keyboardShortcut(.cancelAction)
                }
                Button(completed ? "Done" : plan.action) {
                    if completed {
                        dismiss()
                    } else {
                        onSimulate()
                        completed = true
                    }
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 360)
    }

    private func planRow(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            Text(count, format: .number).fontWeight(.medium)
        }
        .accessibilityElement(children: .combine)
    }
}
