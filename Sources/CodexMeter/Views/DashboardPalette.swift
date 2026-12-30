import AppKit
import SwiftUI

/// Shared by the Mac app and WidgetKit extension; light colors match the UI palette.
enum DashboardPalette {
    // Reserve color for the remaining-quota arc and small status cues.
    static let ink = adaptive(light: 0x191919, dark: 0xF5F5F5)
    static let secondaryInk = adaptive(light: 0x626262, dark: 0xB5B5B5)
    static let accent = adaptive(light: 0x262626, dark: 0xE8E8E8)
    static let selection = adaptive(light: 0xEAEAEA, dark: 0x404040)
    static let chart = accent
    static let progress = adaptive(light: 0x505050, dark: 0xC9C9C9)
    static let divider = adaptive(light: 0xE4E4E4, dark: 0x3A3A3A)
    static let canvas = adaptive(light: 0xF5F5F5, dark: 0x171717)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x232323)
    static let hover = adaptive(light: 0xF4F4F4, dark: 0x303030)

    // The small popover needs a stable surface even over a bright wallpaper.
    static let popoverBackground = surface
    static let popoverSecondaryInk = secondaryInk

    // Only the quota ring uses traffic-light colors. Positive tips stay blue.
    static func quotaRingColor(_ tint: QuotaRemainingTint) -> Color {
        switch tint {
        case .unknown: secondaryInk
        case .green: adaptive(light: 0x188848, dark: 0x50D982)
        case .yellow: adaptive(light: 0xB88900, dark: 0xFFD34D)
        case .red: adaptive(light: 0xD63B35, dark: 0xFF6961)
        }
    }

    static func quotaColor(_ tint: QuotaRemainingTint) -> Color {
        Color(nsColor: quotaNSColor(tint))
    }

    static func quotaNSColor(_ tint: QuotaRemainingTint) -> NSColor {
        switch tint {
        case .unknown: .labelColor
        case .green: adaptiveNSColor(light: 0x4266A0, dark: 0x91B8F6)
        case .yellow: adaptiveNSColor(light: 0x996111, dark: 0xF1BE6D)
        case .red: adaptiveNSColor(light: 0xB3473E, dark: 0xFF998D)
        }
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: adaptiveNSColor(light: light, dark: dark))
    }

    private static func adaptiveNSColor(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: Double((hex >> 16) & 0xFF) / 255,
                green: Double((hex >> 8) & 0xFF) / 255,
                blue: Double(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

/// Keep the geometry and stale treatment consistent on all four surfaces.
struct QuotaGauge: View {
    let sample: QuotaSampleState
    let diameter: CGFloat
    var caption: String? = nil
    var sourceIsStale = false

    private var stale: Bool { sourceIsStale || sample.isStale }

    var body: some View {
        let line: CGFloat = diameter >= 90 ? 8 : 5
        let tone = DashboardPalette.quotaRingColor(sample.remainingTint)
        let number = sample.recordedRemaining.map { "\($0)%" } ?? "—"
        ZStack {
            Circle().strokeBorder(sample.recordedPercent == 100 ? tone.opacity(0.35) : Color.primary.opacity(0.10),
                                  lineWidth: line)
            if let percent = sample.recordedPercent, percent < 100 {
                Circle().inset(by: line / 2).trim(from: 0, to: (100 - percent) / 100)
                    .stroke(tone.opacity(stale ? 0.65 : 1),
                            style: StrokeStyle(lineWidth: line, lineCap: .round, dash: stale ? [3, line + 3] : []))
                    .rotationEffect(.degrees(-90))
            }
            VStack(spacing: 1) {
                Text(number)
                    .font(.system(size: diameter * (caption == nil ? 0.36 : 0.27), weight: .bold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.62)
                if let caption {
                    Text(caption).font(.caption2).foregroundStyle(DashboardPalette.secondaryInk)
                }
            }
            .padding(.horizontal, line + 3)
        }
        .frame(width: diameter, height: diameter)
        .overlay(alignment: .topTrailing) {
            if caption != nil, !stale, sample.remainingTint == .red || sample.remainingTint == .yellow {
                let low = sample.remainingTint == .red
                Image(systemName: low ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(DashboardPalette.quotaColor(sample.remainingTint))
                    .accessibilityLabel(low ? "额度紧张" : "剩余额度不超过一半")
            }
        }
        .accessibilityElement(children: .combine)
        .help(sample.description)
    }
}
