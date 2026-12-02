import SwiftUI

/// OSKARs Charakter einstellen. Der Schwarm oben reagiert live auf jeden Regler,
/// darunter steht, wie OSKAR mit diesen Einstellungen antworten würde.
struct PersonalityView: View {
    @State private var p = Prefs.personality
    @FocusState private var noteFocused: Bool

    private let glow = Color(red: 0.42, green: 0.72, blue: 1)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                stage
                presets
                    .padding(.top, 22)
                VStack(spacing: 26) {
                    ForEach(Personality.Trait.allCases) { t in
                        TraitDial(trait: t, value: binding(t), glow: glow)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 30)

                address
                    .padding(.horizontal, 20)
                    .padding(.top, 34)
                note
                    .padding(.horizontal, 20)
                    .padding(.top, 30)
                    .padding(.bottom, 40)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .navigationTitle("Persönlichkeit")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        #endif
        .onChange(of: p) { _, new in
            Prefs.personality = new
            SwarmSignal.shared.feel(new.mood, hold: 5)
            SwarmSignal.shared.pulse(0.35)
        }
        .onAppear { SwarmSignal.shared.feel(p.mood, hold: 5) }
    }

    private func binding(_ t: Personality.Trait) -> Binding<Double> {
        Binding(get: { p[t] }, set: { p[t] = $0 })
    }

    // MARK: Bühne – Schwarm und Hörprobe

    private var stage: some View {
        VStack(spacing: 14) {
            SwarmView()
                .frame(height: 210)
                .frame(maxWidth: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            Text(p.sample)
                .font(.system(.title3, design: .rounded).weight(.medium))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 520)
                // Platz für bis zu vier Zeilen reservieren, damit die Regler beim Umschreiben nicht springen
                .frame(minHeight: 110)
                .padding(.horizontal, 28)
                .contentTransition(.interpolate)
                .animation(.easeOut(duration: 0.35), value: p.sample)
                .accessibilityLabel("Beispielantwort: \(p.sample)")

            Button {
                Task { await SpeechOutput.shared.speak("[\(p.mood.rawValue)] \(p.sample)") }
            } label: {
                Label("Anhören", systemImage: "waveform")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(glow.opacity(0.16), in: Capsule())
                    .foregroundStyle(glow)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Liest die Beispielantwort mit OSKARs Stimme vor")
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
    }

    // MARK: Charaktere

    private var presets: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Personality.presets) { pre in
                    let on = p.matches(pre.value)
                    Button {
                        var v = pre.value
                        v.note = p.note
                        withAnimation(.spring(duration: 0.5, bounce: 0.25)) { p = v }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Label(pre.id, systemImage: pre.symbol)
                                .font(.subheadline.weight(.semibold))
                            Text(pre.blurb)
                                .font(.caption)
                                .foregroundStyle(on ? .white.opacity(0.85) : .white.opacity(0.55))
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(on ? glow.opacity(0.32) : .white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(on ? glow.opacity(0.9) : .white.opacity(0.08), lineWidth: 1))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: Anrede und eigene Note

    private var address: some View {
        HStack {
            Text("Anrede")
                .font(.headline)
                .foregroundStyle(.white)
            Spacer()
            Picker("Anrede", selection: $p.formal) {
                Text("du").tag(false)
                Text("Sie").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 140)
        }
    }

    private var note: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Eigene Note")
                .font(.headline)
                .foregroundStyle(.white)
            TextField("z. B. Nenn mich Chef. Erinnere mich ab und zu ans Trinken.", text: $p.note, axis: .vertical)
                .lineLimit(2...6)
                .focused($noteFocused)
                .padding(14)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(noteFocused ? glow.opacity(0.8) : .white.opacity(0.08), lineWidth: 1))
                .animation(.easeOut(duration: 0.2), value: noteFocused)
            Text("OSKAR hält sich daran, solange es nicht gegen deine Sicherheit oder die Werkzeuge verstößt.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
        }
    }
}

/// Regler zwischen zwei Polen. Der nähere Pol leuchtet auf, der Knopf ist ein glühender Schwarmpunkt.
private struct TraitDial: View {
    let trait: Personality.Trait
    @Binding var value: Double
    let glow: Color
    @State private var dragging = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                pole(trait.poles.0, weight: 1 - value)
                Spacer()
                pole(trait.poles.1, weight: value)
            }
            .overlay(alignment: .center) {
                Text(trait.title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
            GeometryReader { geo in
                let w = geo.size.width
                let x = CGFloat(value) * w
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.1)).frame(height: 4)
                    // Ausschlag von der Mitte zum Knopf
                    Capsule()
                        .fill(glow.opacity(0.55))
                        .frame(width: abs(x - w / 2), height: 4)
                        .offset(x: min(x, w / 2))
                    Rectangle().fill(.white.opacity(0.25)).frame(width: 1, height: 10).offset(x: w / 2)
                    Circle()
                        .fill(.white)
                        .frame(width: dragging ? 26 : 20, height: dragging ? 26 : 20)
                        .shadow(color: glow.opacity(0.9), radius: dragging ? 14 : 8, x: 0, y: 2)
                        .offset(x: x - (dragging ? 13 : 10))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        dragging = true
                        value = min(1, max(0, Double(g.location.x / w)))
                    }
                    .onEnded { _ in dragging = false })
                .animation(.spring(duration: 0.25), value: dragging)
            }
            .frame(height: 30)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(trait.title)
        .accessibilityValue("\(Int(value * 100)) Prozent, von \(trait.poles.0) bis \(trait.poles.1)")
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: value = min(1, value + 0.1)
            case .decrement: value = max(0, value - 0.1)
            @unknown default: break
            }
        }
    }

    private func pole(_ text: String, weight: Double) -> some View {
        Text(text)
            .font(.body.weight(weight > 0.6 ? .semibold : .regular))
            .foregroundStyle(.white.opacity(0.45 + 0.55 * weight))
            .animation(.easeOut(duration: 0.2), value: weight > 0.6)
    }
}
