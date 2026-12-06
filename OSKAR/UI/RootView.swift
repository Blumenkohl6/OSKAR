import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var input = ""
    @State private var showSettings = false
    @State private var showSafeWake = false
    /// Textfeld ist standardmäßig versteckt – nach oben wischen zeigt es, nach unten wischen versteckt es.
    @State private var showInput = false
    @FocusState private var inputFocused: Bool
    @State private var browser = OskarBrowser.shared

    private let accent = Color(red: 0.35, green: 0.65, blue: 1)

    var body: some View {
        ZStack {
            #if os(iOS)
            // OSKARs Browser lebt auf iPhone/iPad unsichtbar hier, damit Seiten auch ohne Ansicht laufen.
            // Auf dem Mac läuft er ohne Fenster – im Fenster würde AppKit ihm alle Klicks geben.
            HiddenBrowserSlot()
            #endif
            SwarmView()
                .ignoresSafeArea()
                // Chat offen → Schwarm tritt weichgezeichnet in den Hintergrund
                .blur(radius: showInput ? 14 : 0)
                .opacity(showInput ? 0.7 : 1)
                .onTapGesture { model.tapToTalk() }
                #if DEBUG
                // Debug: langer Druck schaltet die Schwarm-Modi durch (zum Begutachten ohne Modell).
                .onLongPressGesture {
                    let all = SwarmMode.allCases
                    let i = all.firstIndex(of: SwarmSignal.shared.mode) ?? 0
                    SwarmSignal.shared.mode = all[(i + 1) % all.count]
                    if SwarmSignal.shared.mode == .speaking { SwarmSignal.shared.pulse(0.8) }
                }
                #endif

            VStack(spacing: 0) {
                topBar
                Spacer()
                transcript
                if showInput {
                    inputBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    swipeHint
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showSafeWake) { SafeWakeView() }
        // Browser legt sich bildschirmfüllend über alles (kein Sheet)
        .overlay {
            if browser.showSheet {
                BrowserOverlay()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.3), value: browser.showSheet)
        .alert("Erlauben?", isPresented: Binding(get: { browser.pendingConfirmation != nil },
                                                set: { if !$0, browser.pendingConfirmation != nil { browser.answer(false) } })) {
            Button("Erlauben") { browser.answer(true) }
            Button("Nicht erlauben", role: .cancel) { browser.answer(false) }
            Button("Selbst ansehen") { browser.answer(false); browser.showSheet = true }
        } message: {
            Text(browser.pendingConfirmation ?? "")
        }
        .onAppear { if model.needsSetup { showSettings = true } }
        .contentShape(Rectangle())
        .simultaneousGesture(swipe) // überall auf dem Bildschirm wischbar
        .animation(.spring(duration: 0.35), value: showInput)
    }

    /// Hoch wischen → Textfeld zeigen, runter wischen → verstecken.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 30)
            .onEnded { v in
                let dy = v.translation.height
                guard abs(dy) > abs(v.translation.width) else { return }
                if dy < -40 { showInput = true; inputFocused = true }
                if dy > 40 { inputFocused = false; showInput = false }
            }
    }

    private var swipeHint: some View {
        Capsule()
            .fill(.white.opacity(0.18))
            .frame(width: 44, height: 5)
            .padding(.top, 14)
            .padding(.bottom, 4)
            .accessibilityLabel("Nach oben wischen zum Tippen")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showInput = true; inputFocused = true }
    }

    private var topBar: some View {
        // Titel liegt unabhängig von den Knöpfen immer exakt in der Bildschirmmitte
        ZStack {
            VStack(spacing: 2) {
                Text("OSKAR")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .tracking(6)
                    .foregroundStyle(accent.opacity(0.8))
                if !model.backendLabel.isEmpty {
                    Text(model.backendLabel)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
            HStack {
                iconButton("sun.horizon", label: "Morning Briefing") { showSafeWake = true }
                Spacer()
                if browser.used {
                    iconButton(browser.isLoading ? "globe.badge.chevron.backward" : "globe", label: "OSKAR-Browser") { browser.showSheet = true }
                }
                iconButton("gearshape", label: "Einstellungen") { showSettings = true }
            }
        }
        .padding(.top, 8)
    }

    private var transcript: some View {
        VStack(spacing: 8) {
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.footnote.monospaced())
                    .foregroundStyle(accent)
                    .transition(.opacity)
            }
            if !model.partial.isEmpty {
                Text(model.partial)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
            // Chat-Verlauf nur zusammen mit dem Textfeld (nach Hochwischen)
            if showInput && !model.lines.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.lines.suffix(12)) { line in
                            bubble(line).id(line.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 360)
                .scrollIndicators(.hidden)
                .onChange(of: model.lines) { _, l in
                    withAnimation { proxy.scrollTo(l.last?.id, anchor: .bottom) }
                }
            }
            }
        }
        .frame(maxWidth: 640)
        .animation(.easeInOut(duration: 0.25), value: model.status)
        .animation(.easeOut(duration: 0.8), value: model.partial.isEmpty)
    }

    private func bubble(_ line: ChatLine) -> some View {
        HStack {
            if line.role == .user { Spacer(minLength: 40) }
            styled(line)
                .font(line.role == .system ? .caption : .callout)
                .foregroundStyle(line.role == .system ? .white.opacity(0.5) : .white.opacity(0.92))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(line.role == .user ? accent.opacity(0.22) : .white.opacity(line.role == .system ? 0.03 : 0.07),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .textSelection(.enabled)
            if line.role != .user { Spacer(minLength: 40) }
        }
    }

    /// OSKAR-Antworten: Emotions-Tags werden als kleine farbige Markierung angezeigt statt als „[freude]“.
    private func styled(_ line: ChatLine) -> Text {
        guard line.role == .oskar else { return Text(line.text) }
        let parsed = EmotionText(line.text)
        guard !parsed.marks.isEmpty else { return Text(line.text) }
        return parsed.segments.reduce(Text("")) { acc, seg in
            var t = acc
            if let e = seg.emotion {
                let c = e.feel.tint
                t = t + Text("◆ \(e.label) ")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(Color(red: Double(c.x) * 0.9, green: Double(c.y) * 0.9, blue: Double(c.z)))
            }
            return t + Text(seg.text)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("Frag OSKAR …", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(submit)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.white.opacity(0.08), in: Capsule())

            if !input.isEmpty {
                circleButton("arrow.up", filled: true, label: "Senden", action: submit)
            }
        }
        .frame(maxWidth: 640)
        .padding(.top, 8)
    }

    private func submit() {
        let t = input
        input = ""
        model.submitTyped(t)
    }

    private func iconButton(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle()) // ganze 44×44-Fläche tippbar, nicht nur die Symbol-Linien
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func circleButton(_ name: String, filled: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(filled ? .black : .white)
                .frame(width: 44, height: 44)
                .background(filled ? accent : .white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

#Preview {
    RootView().environment(AppModel())
}
