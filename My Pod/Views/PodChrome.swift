import SwiftUI

extension View {
    @ViewBuilder
    func podCapsuleButton(prominent: Bool = false) -> some View {
        if #available(macOS 26, *) {
            if prominent {
                buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
            } else {
                buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            self
        }
    }

    func podDetailCard(inset: CGFloat = 16) -> some View {
        padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(.separator.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }

    func podBrowserRow(highlighted: Bool = false) -> some View {
        background(
            highlighted ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.035),
            in: .rect(cornerRadius: 12)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(highlighted ? Color.accentColor.opacity(0.38) : .clear, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

struct PodBrowserIcon: View {
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        Image(systemName: systemImage)
            .font(.callout.weight(.semibold))
            .foregroundStyle(tint)
            .frame(width: 28, height: 28)
            .background(tint.opacity(0.13), in: .rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

struct PodBrowserHeading: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            PodBrowserIcon(systemImage: systemImage)
            Text(title)
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
        }
    }
}

struct PodDetailHeading: View {
    let title: String
    let systemImage: String
    var tint: Color = .accentColor

    var body: some View {
        Label {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
        }
        .font(.headline)
        .accessibilityAddTraits(.isHeader)
        .help(title)
    }
}

struct PodChromeTint: View {
    var body: some View {
        LinearGradient(
            colors: [.accentColor.opacity(0.09), .clear, .indigo.opacity(0.10)],
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}

@available(macOS 26, *)
struct PodGlassTabs<Item: Hashable>: View {
    let tabs: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    let symbol: (Item) -> String
    let accessibilityLabel: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var activeTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    selection = tab
                } label: {
                    Label(title(tab), systemImage: symbol(tab))
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background {
                            if selection == tab {
                                Capsule()
                                    .fill(Color.accentColor.opacity(0.16))
                                    .overlay {
                                        Capsule().strokeBorder(Color.accentColor.opacity(0.16), lineWidth: 1)
                                    }
                                    .matchedGeometryEffect(id: "selection", in: activeTab)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .help(title(tab))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: selection)
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}
