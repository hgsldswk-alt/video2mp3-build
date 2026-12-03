import SwiftUI

enum Theme {
    static let forest = Color(red: 31 / 255, green: 111 / 255, blue: 92 / 255)
    static let amber = Color(red: 242 / 255, green: 169 / 255, blue: 59 / 255)
    static let mist = Color(red: 70 / 255, green: 111 / 255, blue: 128 / 255)
    static let warm = Color(red: 247 / 255, green: 245 / 255, blue: 239 / 255)
    static let ink = Color(red: 25 / 255, green: 44 / 255, blue: 38 / 255)
    static let soft = Color(red: 226 / 255, green: 239 / 255, blue: 231 / 255)
    static let line = Color(red: 220 / 255, green: 227 / 255, blue: 216 / 255)
    static let ochre = Color(red: 111 / 255, green: 73 / 255, blue: 12 / 255)
    static let goldWash = Color(red: 252 / 255, green: 246 / 255, blue: 231 / 255)
    static let hero = LinearGradient(colors: [soft, Color(red: 249 / 255, green: 241 / 255, blue: 221 / 255)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct Surface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Theme.line, lineWidth: 1).allowsHitTesting(false))
            .shadow(color: Theme.ink.opacity(0.07), radius: 12, x: 0, y: 4)
    }
}

extension View {
    func surface() -> some View { modifier(Surface()) }
}

struct Page<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 21) { content }
                .frame(maxWidth: 520)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.warm.ignoresSafeArea())
        .foregroundStyle(Theme.ink)
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    let id: String
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: prominent ? 52 : 44)
                .padding(.horizontal, 8)
                .foregroundStyle(prominent ? .white : Theme.forest)
                .background(prominent ? Theme.forest : Theme.soft, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

struct IconMark: View {
    let icon: String
    var color = Theme.forest
    var size = 40.0

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityHidden(true)
    }
}

struct Badge: View {
    let text: String
    var color = Theme.forest

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

struct IconRow: View {
    let title: String
    var detail: String? = nil
    let icon: String
    var color = Theme.forest
    var badge: String? = nil
    var arrow = true

    var body: some View {
        HStack(spacing: 11) {
            IconMark(icon: icon, color: color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let detail { Text(detail).font(.caption).foregroundStyle(Theme.mist).lineLimit(3) }
            }
            Spacer(minLength: 6)
            if let badge { Badge(text: badge, color: color) }
            if arrow { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.mist) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct QualityGrid: View {
    let selected: Quality
    let select: (Quality) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: typeSize.isAccessibilitySize ? 1 : 2),
                  spacing: 8) {
            ForEach(Quality.allCases) { quality in
                Button { select(quality) } label: {
                    HStack(spacing: 7) {
                        IconMark(icon: quality.icon, color: quality == .original ? Theme.mist : Theme.forest, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quality.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            Text(quality.detail).font(.caption2).foregroundStyle(Theme.mist).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        if selected == quality {
                            Image(systemName: "checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Theme.ochre)
                                .padding(5)
                                .background(Theme.amber, in: Circle())
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(selected == quality ? Theme.goldWash : .white, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(selected == quality ? Theme.ochre : Theme.line,
                                                                              lineWidth: 1))
                    .shadow(color: Theme.ink.opacity(0.06), radius: 8, x: 0, y: 4)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == quality ? .isSelected : [])
                .accessibilityIdentifier("quality.\(quality.rawValue)")
            }
        }
    }
}

struct AudioWave: View {
    let peaks: [Float]
    var selected: ClosedRange<Double> = 0...1
    var position: Double? = nil

    var body: some View {
        Canvas { context, size in
            let inner = max(1, size.width - 20)
            let step = inner / Double(max(1, peaks.count))
            let maximum = max(0.05, peaks.max() ?? 0.05)
            for (index, peak) in peaks.enumerated() {
                let x = 10 + Double(index) * step
                let ratio = Double(index) / Double(max(1, peaks.count - 1))
                let h = max(1.8, Double(peak / maximum) * (size.height - 18))
                let rect = CGRect(x: x, y: (size.height - h) / 2, width: max(step * 0.6, 1), height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(selected.contains(ratio) ? Theme.forest : Theme.mist.opacity(0.30)))
            }
            if let position {
                let x = 10 + min(1, max(0, position)) * inner
                context.fill(Path(roundedRect: CGRect(x: x - 1, y: 7, width: 2, height: size.height - 14), cornerRadius: 1),
                             with: .color(Theme.ochre))
            }
        }
        .frame(height: 74)
        .background(Theme.soft.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
    }
}

struct Notice: View {
    let text: String
    var error = false

    var body: some View {
        Label(text, systemImage: error ? "exclamationmark.circle" : "info.circle")
            .font(.subheadline)
            .foregroundStyle(error ? Theme.ochre : Theme.mist)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(error ? Theme.goldWash : Theme.mist.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
    }
}
