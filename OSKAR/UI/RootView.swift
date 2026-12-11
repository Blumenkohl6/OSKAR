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
    @State private var gate = ConfirmGate.shared
    @State private var inputHeight: CGFloat = 0
    @AppStorage("chatHeight") private var chatHeight: Double = 460
    @AppStorage("chatFontSize") private var chatFontSize: Double = 15
    @AppStorage("chatFontDesign") private var chatFontDesign = "default"
    private var chatStyle: ChatStyle { ChatStyle(size: chatFontSize, design: ChatStyle.design(chatFontDesign)) }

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
                // Doppelklick bricht den Denkprozess ab (muss vor dem Einzelklick stehen)
                .onTapGesture(count: 2) { model.cancelThinking() }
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
        .alert("Erlauben?", isPresented: Binding(get: { gate.pending != nil },
                                                set: { if !$0, gate.pending != nil { gate.answer(false) } })) {
            Button("Erlauben", role: .destructive) { gate.answer(true) }
            Button("Nicht erlauben", role: .cancel) { gate.answer(false) }
            if gate.offerBrowser {
                Button("Selbst ansehen") { gate.answer(false); browser.showSheet = true }
            }
        } message: {
            Text(gate.pending ?? "")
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
                        ForEach(chatItems) { item in
                            switch item {
                            case .line(let line): bubble(line).id(item.id)
                            case .steps(let steps):
                                ToolStepsView(steps: steps, accent: accent,
                                              active: model.isBusy && item.id == chatItems.last?.id)
                                    .id(item.id)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: chatHeight)
                .scrollIndicators(.hidden)
                .environment(\.chatStyle, chatStyle)
                .onChange(of: model.lines) { _, _ in
                    withAnimation { proxy.scrollTo(chatItems.last?.id, anchor: .bottom) }
                }
            }
            }
        }
        .frame(maxWidth: 640)
        .animation(.easeInOut(duration: 0.25), value: model.status)
        .animation(.easeOut(duration: 0.8), value: model.partial.isEmpty)
    }

    /// Verlauf für die Anzeige: aufeinanderfolgende Werkzeugaufrufe werden zu einem Block zusammengefasst.
    private enum ChatItem: Identifiable {
        case line(ChatLine)
        case steps([ChatLine])
        var id: UUID {
            switch self { case .line(let l): l.id; case .steps(let s): s[0].id }
        }
    }

    private var chatItems: [ChatItem] {
        var items: [ChatItem] = []
        for line in model.lines.suffix(80) {
            if line.role == .tool {
                if case .steps(let s) = items.last { items[items.count - 1] = .steps(s + [line]) }
                else { items.append(.steps([line])) }
            } else {
                items.append(.line(line))
            }
        }
        return Array(items.suffix(24))
    }

    private func bubble(_ line: ChatLine) -> some View {
        let copyable = line.role != .system
        // Kopier-Symbol innen in der oberen Ecke: bei OSKAR rechts, bei eigenen Nachrichten links.
        let corner: Alignment = line.role == .user ? .topLeading : .topTrailing
        return HStack(alignment: .bottom) {
            if line.role == .user { Spacer(minLength: 40) }
            Group {
                if line.role == .oskar { oskarText(line.text) }
                else { Text(line.text) }
            }
            .font(line.role == .system ? chatStyle.font(0.82) : chatStyle.font())
            .foregroundStyle(line.role == .system ? .white.opacity(0.5) : .white.opacity(0.92))
            .padding(.horizontal, 12).padding(.vertical, 8)
            // Platz für das Symbol, damit es keinen Text überdeckt
            .padding(line.role == .user ? .leading : .trailing, copyable ? 20 : 0)
            .frame(minHeight: copyable ? 34 : nil)
            .overlay(alignment: corner) {
                if copyable {
                    // Kopiert den reinen Text (ohne Emotions-Marken).
                    CopyButton(text: line.role == .oskar ? EmotionText(line.text).plain : line.text)
                        .padding(5)
                }
            }
            .background(line.role == .user ? accent.opacity(0.22) : .white.opacity(line.role == .system ? 0.03 : 0.07),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .textSelection(.enabled)
            if line.role != .user { Spacer(minLength: 40) }
        }
    }

    /// OSKAR-Antworten: Markdown sauber dargestellt. Tags in eckigen Klammern werden nicht angezeigt –
    /// sie steuern nur Schwarm und Stimmlage.
    private func oskarText(_ raw: String) -> some View {
        MarkdownText(text: EmotionText(raw).plain)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            // Wächst mit dem Text bis zu 8 Zeilen, danach scrollt das Feld vertikal.
            // Return schickt ab, Shift+Return macht eine neue Zeile.
            ZStack(alignment: .topLeading) {
                // Unsichtbarer Messtext: bestimmt die Höhe des Editors.
                Text(input.isEmpty ? " " : input + (input.hasSuffix("\n") ? " " : ""))
                    .font(chatStyle.font())
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inputHeight = $0 }

                TextEditor(text: $input)
                    .font(chatStyle.font())
                    .scrollContentBackground(.hidden)
                    .scrollIndicators(.automatic)
                    .focused($inputFocused)
                    .frame(height: min(max(inputHeight, lineHeight), lineHeight * 8))
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) { return .ignored }
                        submit()
                        return .handled
                    }

                if input.isEmpty {
                    Text("Frag OSKAR …")
                        .font(chatStyle.font())
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(minHeight: 44)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))

            if !input.isEmpty {
                circleButton("arrow.up", filled: true, label: "Senden", action: submit)
            }
        }
        .frame(maxWidth: 640)
        .padding(.top, 8)
    }

    /// Höhe einer Zeile in der gewählten Chat-Schrift (für Mindest- und Maximalhöhe des Eingabefelds).
    private var lineHeight: CGFloat { (chatFontSize * 1.3).rounded(.up) }

    private func submit() {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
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
