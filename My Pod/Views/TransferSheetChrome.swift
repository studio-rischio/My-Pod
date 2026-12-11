import SwiftUI

enum TransferSheetStage: Hashable {
    case planning, review, running, finished, failed
}

struct TransferSheetChrome<Status: View, Content: View, Footer: View>: View {
    let title: String
    let stage: TransferSheetStage
    var subtitle: String? = nil
    @ViewBuilder let status: () -> Status
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    @State private var contentHeight: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 44, height: 44)
                    .background(Color.accentColor.opacity(0.14), in: .rect(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                status()
                    .fixedSize()
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .background { PodChromeTint() }

            Divider()

            ScrollView {
                content()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.height
                    } action: { height in
                        guard height > 0 else { return }
                        contentHeight = height.rounded(.up)
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(contentHeight, 384))
            .id(stage)

            Divider()

            footer()
                .controlSize(.large)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.regularMaterial)
        }
        .frame(width: 560)
    }
}

struct TransferStatusBadge: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor
    var busy = false

    var body: some View {
        HStack(spacing: 4) {
            if busy {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            Text(title)
                .foregroundStyle(.primary)
        }
        .font(.caption.weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(0.10), in: .capsule)
    }
}

struct TransferResultHeading: View {
    let title: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(tint)
        }
        .font(.title3.weight(.semibold))
        .accessibilityAddTraits(.isHeader)
    }
}

struct TransferMetrics<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
            alignment: .leading,
            spacing: 8,
            content: content
        )
    }
}

struct TransferMetric: View {
    let title: String
    let count: Int
    let systemImage: String
    let tint: Color
    var bytes: UInt64? = nil

    var body: some View {
        HStack(spacing: 8) {
            PodBrowserIcon(systemImage: systemImage, tint: tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(count, format: .number)
                    .font(.title3.weight(.semibold).monospacedDigit())
            }
            Spacer(minLength: 4)
            if let bytes, bytes > 0 {
                Text(SyncEngine.byteString(bytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .podDetailCard(inset: 12)
        .accessibilityElement(children: .combine)
    }
}
