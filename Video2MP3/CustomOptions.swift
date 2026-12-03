import SwiftUI

struct CustomOptions: View {
    @Binding var settings: ExportSettings
    var duration: Double?
    var waveform: [Float] = []

    @State private var limitText = ""
    @State private var customLimit = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L.t("quality.customDetail")).font(.headline)
            formatRow
            if let duration { selection(duration) }
            effectRow
            sizeRow
        }
        .padding(14)
        .surface()
        .onAppear {
            if let maximum = settings.maximumBytes, maximum != 5_000_000, maximum != 10_000_000 {
                customLimit = true
                if maximum > 0 { limitText = String(Double(maximum) / 1_000_000) }
            }
        }
    }

    private var formatRow: some View {
        HStack {
            Picker(L.t("custom.format"), selection: $settings.kind) {
                ForEach(AudioKind.allCases) { kind in Text(kind.label).tag(kind).accessibilityIdentifier("custom.format.\(kind.rawValue)") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("custom.format")
            if !settings.kind.lossless { bitrateMenu }
        }
    }

    private var bitrateMenu: some View {
        Group {
            Menu {
                ForEach(ExportSettings.rates, id: \.self) { rate in
                    Button(L.format("audio.bitrate", rate)) { settings.bitrate = rate }
                        .accessibilityIdentifier("custom.rate.\(rate)")
                }
            } label: {
                Label(L.format("audio.bitrate", settings.bitrate), systemImage: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 44)
            }
            .accessibilityLabel(L.t("custom.bitrate"))
            .accessibilityValue(L.format("audio.bitrate", settings.bitrate))
            .accessibilityIdentifier("custom.bitrate")
        }
    }

    private func selection(_ duration: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L.t("custom.trim"), isOn: Binding(get: { settings.trimStart != nil || settings.trimEnd != nil }, set: { enabled in
                settings.trimStart = enabled ? 0 : nil
                settings.trimEnd = nil
            }))
            .accessibilityIdentifier("custom.trim")
            if !settings.isWhole {
                SelectionWave(peaks: waveform, duration: duration, start: $settings.trimStart, end: $settings.trimEnd)
                HStack(alignment: .top, spacing: 10) {
                    TimeInput(title: L.t("custom.start"), id: "custom.start", time: $settings.trimStart, defaultTime: 0)
                    TimeInput(title: L.t("custom.end"), id: "custom.end", time: $settings.trimEnd, defaultTime: duration)
                }
                if (try? AudioRange.resolve(start: settings.trimStart, end: settings.trimEnd, duration: duration)) == nil {
                    Notice(text: L.t("error.range"), error: true)
                }
            }
        }
    }

    private var effectRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            fade(L.t("custom.fadeIn"), id: "custom.fadeIn", value: $settings.fades.fadeIn)
            fade(L.t("custom.fadeOut"), id: "custom.fadeOut", value: $settings.fades.fadeOut)
            Toggle(L.t("custom.normalize"), isOn: $settings.normalize)
                .accessibilityIdentifier("custom.normalize")
            if settings.normalize {
                Text(L.t("custom.normalizeNote")).font(.caption).foregroundStyle(Theme.mist)
            }
        }
    }

    private func fade(_ title: String, id: String, value: Binding<Double>) -> some View {
        VStack(spacing: 4) {
            Toggle(title, isOn: Binding(get: { value.wrappedValue > 0 }, set: { value.wrappedValue = $0 ? 1 : 0 }))
                .accessibilityIdentifier(id)
            if value.wrappedValue > 0 {
                Stepper(L.format("custom.fadeLength", value.wrappedValue), value: value, in: 0.25...10, step: 0.25)
                    .font(.subheadline)
                    .accessibilityIdentifier(id + ".length")
            }
        }
    }

    private var sizeRow: some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            Text(L.t("custom.limit")).font(.subheadline.weight(.semibold))
            Menu {
                Button(L.t("custom.unlimited")) { chooseLimit(nil) }.accessibilityIdentifier("custom.limit.none")
                Button("5 MB") { chooseLimit(5_000_000) }.accessibilityIdentifier("custom.limit.five")
                Button("10 MB") { chooseLimit(10_000_000) }.accessibilityIdentifier("custom.limit.ten")
                Button(L.t("quality.custom")) {
                    customLimit = true
                    updateLimit()
                }
                .accessibilityIdentifier("custom.limit.custom")
            } label: {
                Label(customLimit ? L.t("quality.custom") : (settings.maximumBytes.map(L.bytes) ?? L.t("custom.unlimited")),
                      systemImage: "chevron.up.chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("custom.limit")
            if customLimit {
                HStack {
                    TextField(L.t("custom.megabytes"), text: $limitText).keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("custom.limitMB")
                        .onChange(of: limitText) { _, _ in updateLimit() }
                    Text("MB").font(.caption)
                }
            }
            if settings.maximumBytes == 0 { Notice(text: L.t("custom.invalidLimit"), error: true) }
        }
    }

    private func chooseLimit(_ bytes: Int64?) {
        customLimit = false
        settings.maximumBytes = bytes
    }

    private func updateLimit() {
        let raw = limitText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        if let value = Double(raw), value.isFinite, value >= 0.001, value <= 100_000 {
            settings.maximumBytes = Int64((value * 1_000_000).rounded())
        } else {
            settings.maximumBytes = 0
        }
    }
}

private struct TimeInput: View {
    let title: String
    let id: String
    @Binding var time: Double?
    let defaultTime: Double

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(Theme.mist)
            TextField(title, text: $draft).textFieldStyle(.roundedBorder)
                .keyboardType(.numbersAndPunctuation).focused($focused)
                .submitLabel(.done)
                .onSubmit { focused = false }
                .accessibilityIdentifier(id)
                .onChange(of: draft) { _, value in
                    if focused { time = AudioRange.seconds(value) ?? -1 }
                }
                .onChange(of: time) { _, _ in if !focused { refresh() } }
                .onAppear(perform: refresh)
        }
    }

    private func refresh() {
        let value = time ?? defaultTime
        if value >= 0 {
            let millis = floor(value * 1_000) / 1_000
            draft = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), millis)
        }
    }
}

private struct SelectionWave: View {
    let peaks: [Float]
    let duration: Double
    @Binding var start: Double?
    @Binding var end: Double?

    private var lower: Double { max(0, min(1, (start ?? 0) / duration)) }
    private var upper: Double { max(lower, min(1, (end ?? duration) / duration)) }

    var body: some View {
        AudioWave(peaks: peaks, selected: lower...upper)
            .overlay {
                GeometryReader { size in
                    handle(fromStart: true, width: size.size.width, height: size.size.height)
                    handle(fromStart: false, width: size.size.width, height: size.size.height)
                }
                .coordinateSpace(name: "wave.selection")
            }
    }

    private func handle(fromStart: Bool, width: Double, height: Double) -> some View {
        let ratio = fromStart ? lower : upper
        return Capsule()
            .fill(Theme.ochre)
            .frame(width: 5, height: height - 10)
            .frame(width: 36, height: height)
            .contentShape(Rectangle())
            .position(x: 10 + ratio * max(1, width - 20), y: height / 2)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("wave.selection"))
                .onChanged { event in
                    let ratio = min(1, max(0, (event.location.x - 10) / max(1, width - 20)))
                    assign(ratio * duration, fromStart: fromStart)
                })
            .accessibilityElement()
            .accessibilityLabel(fromStart ? L.t("custom.start") : L.t("custom.end"))
            .accessibilityValue(L.time(ratio * duration))
            .accessibilityIdentifier(fromStart ? "custom.waveStart" : "custom.waveEnd")
            .accessibilityAdjustableAction { direction in
                if direction == .increment { assign(ratio * duration + 0.5, fromStart: fromStart) }
                if direction == .decrement { assign(ratio * duration - 0.5, fromStart: fromStart) }
            }
    }

    private func assign(_ value: Double, fromStart: Bool) {
        let gap = min(0.05, duration / 2)
        if fromStart { start = max(0, min(value, upper * duration - gap)) }
        else { end = min(duration, max(value, lower * duration + gap)) }
    }
}
