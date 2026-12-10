import SwiftUI
import AppKit
import BSPCore

/// Tiny uppercase monospaced label, the backbone of the minimalist typography.
struct MicroLabel: View {
    var text: String
    var color: Color = Theme.textDim
    var size: CGFloat = 9
    init(_ text: String, color: Color = Theme.textDim, size: CGFloat = 9) {
        self.text = text; self.color = color; self.size = size
    }
    var body: some View {
        Text(text.uppercased())
            .font(Theme.label(size))
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// A physical-feeling square key with an indicator LED, like a button on retro hardware.
struct HardwareKey: View {
    var title: String
    var glyph: String?
    var led: Color?
    var active: Bool = false
    var width: CGFloat = 52
    var height: CGFloat = 30
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(active ? Theme.text : (hovering ? Theme.keyPressed : Theme.key))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(active ? Color.clear : Theme.hairlineStrong.opacity(0.6), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(active ? 0 : 0.5), radius: 0, x: 0, y: 1)
                if let led {
                    Circle()
                        .fill(led)
                        .frame(width: 4, height: 4)
                        .shadow(color: led.opacity(active ? 0.9 : 0), radius: 3)
                        .opacity(active ? 1 : 0.55)
                        .padding(5)
                }
                VStack(spacing: 1) {
                    if let glyph {
                        Text(glyph)
                            .font(Theme.mono(8, .bold))
                            .foregroundStyle(active ? Theme.base.opacity(0.5) : Theme.textFaint)
                    }
                    Text(title)
                        .font(Theme.label(9.5))
                        .tracking(0.6)
                        .foregroundStyle(active ? Theme.base : Theme.text)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.08), value: active)
    }
}

/// Small flat icon button.
struct IconKey: View {
    var systemName: String
    var active: Bool = false
    var tint: Color = Theme.text
    var help: String = ""
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? Theme.base : tint)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(active ? Theme.text : (hovering ? Theme.keyPressed : Theme.key))
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Panel section header with a hairline rule — like silkscreen on a device.
struct SectionHeader: View {
    var title: String
    var trailing: String?
    var color: Color = Theme.textDim
    var body: some View {
        HStack(spacing: 8) {
            MicroLabel(title, color: color)
            Rectangle().fill(Theme.hairline).frame(height: 0.5)
            if let trailing { MicroLabel(trailing, color: Theme.textFaint) }
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// A section header that folds its section away when clicked.
struct FoldHeader: View {
    var title: String
    var trailing: String?
    @Binding var open: Bool
    var body: some View {
        Button { withAnimation(.easeOut(duration: 0.15)) { open.toggle() } } label: {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.textFaint)
                    .rotationEffect(.degrees(open ? 90 : 0))
                MicroLabel(title, color: Theme.textDim)
                Rectangle().fill(Theme.hairline).frame(height: 0.5)
                if let trailing { MicroLabel(trailing, color: Theme.textFaint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// Numeric field you can type into, nudge with − / +, or scrub by dragging its label.
struct ScrubField: View {
    var label: String
    var value: Int?
    var step: Int = 8
    var range: ClosedRange<Int> = -32768...32767
    var accent: Color = Theme.text
    var labelWidth: CGFloat = 46
    var onCommit: (Int) -> Void

    @State private var text = ""
    @State private var dragStart: Int?
    @State private var preview: Int?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            MicroLabel(label, color: Theme.textDim)
                .frame(width: labelWidth, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { g in
                            guard let base = dragStart ?? value else { return }
                            if dragStart == nil { dragStart = base }
                            let steps = Int((g.translation.width / 6).rounded())
                            preview = clamp(base + steps * max(1, step / 8 == 0 ? 1 : step / 8))
                        }
                        .onEnded { _ in
                            if let p = preview { onCommit(p) }
                            dragStart = nil; preview = nil
                        }
                )
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }

            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.mono(12, .medium))
                .foregroundStyle(preview != nil ? Theme.accent : accent)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .onSubmit { commitText() }
                .onChange(of: focused) { _, f in if !f { commitText() } }
                .frame(minWidth: 40)
                .padding(.horizontal, 6)

            stepButton("minus") { if let v = value { onCommit(clamp(v - step)) } }
            stepButton("plus") { if let v = value { onCommit(clamp(v + step)) } }
        }
        .frame(height: 26)
        .padding(.leading, 8)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.raised))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(focused ? Theme.accent.opacity(0.7) : Theme.hairline, lineWidth: 0.5))
        .onAppear { sync() }
        .onChange(of: value) { _, _ in sync() }
        .onChange(of: preview) { _, p in if let p { text = String(p) } else { sync() } }
    }

    private func stepButton(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Theme.textDim)
                .frame(width: 22, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 0.5) }
    }

    private func sync() { text = value.map(String.init) ?? "—" }

    private func commitText() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let base = value ?? Int(t) else { sync(); return }
        var result: Int?
        if t.hasPrefix("++"), let d = Int(t.dropFirst(2)) { result = base + d }
        else if t.hasPrefix("--"), let d = Int(t.dropFirst(2)) { result = base - d }
        else if let v = Int(t) { result = v }
        if let r = result, r != value { onCommit(clamp(r)) } else { sync() }
    }

    private func clamp(_ v: Int) -> Int { min(range.upperBound, max(range.lowerBound, v)) }
}

/// Square toggle chip for flags.
struct FlagChip: View {
    var short: String
    var full: String
    var state: Bool?   // nil = mixed
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(state == true ? Theme.accent : (state == nil ? Theme.accent.opacity(0.35) : Theme.hairlineStrong))
                    .frame(height: 3)
                Text(short)
                    .font(Theme.label(9))
                    .foregroundStyle(state == true ? Theme.text : Theme.textDim)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(hovering ? Theme.keyPressed : Theme.raised))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(full)
    }
}

/// Swatch showing a texture/flat with its name; click to choose.
struct TextureSwatch: View {
    var label: String
    var name: String?
    var resources: ResourceManager
    var isFlat: Bool
    var missing: Bool = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(Theme.canvas)
                    if let name, name != "-", let img = image(name) {
                        Image(decorative: img, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(2)
                    } else if missing {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.danger)
                    } else {
                        Rectangle().stroke(Theme.hairline, style: StrokeStyle(lineWidth: 0.5, dash: [2, 2])).padding(6)
                    }
                }
                .frame(height: 54)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(hovering ? Theme.accent : Theme.hairline, lineWidth: hovering ? 1 : 0.5))
                MicroLabel(label, color: Theme.textFaint, size: 8)
                Text(name ?? "—")
                    .font(Theme.mono(10, .semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    @MainActor private func image(_ n: String) -> CGImage? {
        isFlat ? ImageCache.shared.flat(n, resources) : ImageCache.shared.texture(n, resources)
    }
}

/// Rotary angle selector with 8 detents, styled like a hardware encoder.
struct AngleDial: View {
    var angle: Int?
    var onChange: (Int) -> Void

    var body: some View {
        ZStack {
            Circle().fill(Theme.raised)
            Circle().strokeBorder(Theme.hairlineStrong, lineWidth: 0.5)
            ForEach(0..<8, id: \.self) { i in
                let a = Double(i) * 45
                let selected = angle == Int(a)
                Button { onChange(Int(a)) } label: {
                    Circle()
                        .fill(selected ? Theme.accent : Theme.textFaint)
                        .frame(width: selected ? 7 : 4, height: selected ? 7 : 4)
                        .frame(width: 16, height: 16)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .offset(x: cos(a * .pi / 180) * 34, y: -sin(a * .pi / 180) * 34)
            }
            if let angle {
                Capsule()
                    .fill(Theme.text)
                    .frame(width: 22, height: 2)
                    .offset(x: 11)
                    .rotationEffect(.degrees(-Double(angle)))
                Circle().fill(Theme.text).frame(width: 6, height: 6)
            }
            VStack {
                Spacer()
                Text(angle.map { "\($0)°" } ?? "—")
                    .font(Theme.mono(9, .semibold))
                    .foregroundStyle(Theme.textDim)
                    .padding(.bottom, 14)
            }
        }
        .frame(width: 92, height: 92)
    }
}

/// Fader-style horizontal slider for light levels.
struct LightFader: View {
    var value: Int?
    var onCommit: (Int) -> Void
    @State private var dragValue: Int?

    var body: some View {
        GeometryReader { geo in
            let v = Double(dragValue ?? value ?? 0) / 255
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(Theme.raised)
                // Tick marks every 16
                HStack(spacing: 0) {
                    ForEach(0..<16, id: \.self) { i in
                        Rectangle().fill(Theme.hairlineStrong).frame(width: 0.5, height: i % 4 == 0 ? 8 : 4)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, 4)
                LinearGradient(colors: [Theme.canvas, Theme.text.opacity(0.9)], startPoint: .leading, endPoint: .trailing)
                    .mask(alignment: .leading) { Rectangle().frame(width: max(0, geo.size.width * v)) }
                    .opacity(0.35)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(dragValue != nil ? Theme.accent : Theme.text)
                    .frame(width: 4, height: geo.size.height - 6)
                    .offset(x: max(0, min(geo.size.width - 4, geo.size.width * v - 2)))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    let raw = Int((g.location.x / geo.size.width * 255).rounded())
                    dragValue = max(0, min(255, (raw + 4) / 8 * 8))
                }
                .onEnded { _ in if let d = dragValue { onCommit(d) }; dragValue = nil })
        }
        .frame(height: 22)
    }
}

/// Monospaced readout row (key: value).
struct Readout: View {
    var key: String
    var value: String
    var valueColor: Color = Theme.text
    var body: some View {
        HStack {
            MicroLabel(key, color: Theme.textFaint)
            Spacer()
            Text(value).font(Theme.mono(11)).foregroundStyle(valueColor).lineLimit(1)
        }
        .frame(height: 18)
    }
}
