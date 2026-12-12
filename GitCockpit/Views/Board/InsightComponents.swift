//
//  InsightComponents.swift
//  Git Cockpit
//
//  Building blocks of the insights tab: cards, metric tiles, legend and bars.
//

import SwiftUI

struct InsightCard<Content: View>: View {
    let title: LocalizedStringKey
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
    }
}

struct MetricTile: View {
    let title: LocalizedStringKey
    let value: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
            Text(detail).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
    }
}

struct FlowLegend: View {
    let items: [(name: String, share: Double)]
    let colors: [String: Color]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items, id: \.name) { item in
                HStack(spacing: 6) {
                    Circle().fill(colors[item.name] ?? .gray).frame(width: 8, height: 8)
                    Text(item.name).font(.callout)
                    Text(item.share.formatted(.percent.precision(.fractionLength(1))))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Horizontal bar made of segments, scaled against `maximum`.
struct StackedBar: View {
    let values: [Int]
    let colors: [Color]
    let maximum: Int

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(values.indices, id: \.self) { index in
                    Rectangle()
                        .fill(colors[index])
                        .frame(width: proxy.size.width * Double(values[index]) / Double(maximum))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
    }
}

// MARK: - Helpers

func formattedShare(_ share: Double) -> String {
    share.formatted(.percent.precision(.fractionLength(1)))
}

extension Color {
    /// `#RRGGBB` as used by Project-Info (GitHub linguist colors).
    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x888888
        func channel(_ shift: UInt64) -> Double { Double((value >> shift) & 0xFF) / 255 }
        self.init(red: channel(16), green: channel(8), blue: channel(0))
    }
}
