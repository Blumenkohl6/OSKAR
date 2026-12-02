import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var input = ""
    @State private var showSettings = false
    @State private var showSafeWake = false
    @FocusState private var inputFocused: Bool

    private let accent = Color(red: 0.35, green: 0.65, blue: 1)

    var body: some View {
        ZStack {
            SwarmView()
                .ignoresSafeArea()
                .onTapGesture { model.listenOnce() }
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
                inputBar
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showSafeWake) { SafeWakeView() }
        .onAppear { if model.needsSetup { showSettings = true } }
    }

    private var topBar: some View {
        HStack {
            iconButton("sun.horizon", label: "SafeWake") { showSafeWake = true }
            Spacer()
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
            Spacer()
            iconButton("gearshape", label: "Einstellungen") { showSettings = true }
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
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.lines.suffix(12)) { line in
                            bubble(line).id(line.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .scrollIndicators(.hidden)
                .onChange(of: model.lines) { _, l in
                    withAnimation { proxy.scrollTo(l.last?.id, anchor: .bottom) }
                }
            }
            .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .init(x: 0.5, y: 0.25)))
        }
        .frame(maxWidth: 640)
        .animation(.easeInOut(duration: 0.25), value: model.status)
    }

    private func bubble(_ line: ChatLine) -> some View {
        HStack {
            if line.role == .user { Spacer(minLength: 40) }
            Text(line.text)
                .font(line.role == .system ? .caption : .callout)
                .foregroundStyle(line.role == .system ? .white.opacity(0.5) : .white.opacity(0.92))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(line.role == .user ? accent.opacity(0.22) : .white.opacity(line.role == .system ? 0.03 : 0.07),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .textSelection(.enabled)
            if line.role != .user { Spacer(minLength: 40) }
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
            } else {
                circleButton("mic.fill", filled: false, label: "Einmal sprechen") { model.listenOnce() }
                circleButton(model.voiceMode ? "waveform.circle.fill" : "waveform", filled: model.voiceMode,
                             label: "Sprachmodus") { model.toggleVoiceMode() }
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

#Preview {
    RootView().environment(AppModel())
}
