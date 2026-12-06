import SwiftUI
import WebKit

/// Hält die eine WKWebView des OSKAR-Browsers. Es gibt einen unsichtbaren Platz (damit Seiten auch im
/// Hintergrund normal laufen) und die sichtbare Ansicht – wer gerade im Fenster ist, bekommt die Web-Ansicht.
@MainActor
final class WebHost {
    #if os(iOS)
    typealias Base = UIView
    #else
    typealias Base = NSView
    #endif

    private static var hosts: [WeakHost] = []
    private struct WeakHost { weak var view: Container? }

    final class Container: Base {
        let visible: Bool
        init(visible: Bool) {
            self.visible = visible
            super.init(frame: .zero)
            WebHost.hosts.append(WeakHost(view: self))
        }
        required init?(coder: NSCoder) { fatalError() }

        #if os(iOS)
        override func didMoveToWindow() { super.didMoveToWindow(); WebHost.rehome() }
        override func layoutSubviews() { super.layoutSubviews(); subviews.first?.frame = bounds }
        #else
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); WebHost.rehome() }
        override func layout() { super.layout(); subviews.first?.frame = bounds }
        // Unsichtbarer Platz nimmt nie Klicks an
        override func hitTest(_ point: NSPoint) -> NSView? { visible ? super.hitTest(point) : nil }
        #endif
    }

    /// Sichtbare Ansicht hat Vorrang, sonst der unsichtbare Platz.
    static func rehome() {
        hosts.removeAll { $0.view == nil }
        let inWindow = hosts.compactMap(\.view).filter { $0.window != nil }
        guard let target = inWindow.first(where: \.visible) ?? inWindow.first else { return }
        let web = OskarBrowser.shared.webView
        if web.superview !== target {
            web.removeFromSuperview()
            web.frame = target.bounds.isEmpty ? CGRect(origin: .zero, size: OskarBrowser.screenSize) : target.bounds
            #if os(iOS)
            web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            #else
            web.autoresizingMask = [.width, .height]
            #endif
            target.addSubview(web)
        }
    }
}

#if os(iOS)
struct WebSlot: UIViewRepresentable {
    let visible: Bool
    func makeUIView(context: Context) -> WebHost.Container { WebHost.Container(visible: visible) }
    func updateUIView(_ v: WebHost.Container, context: Context) {}
}
#else
struct WebSlot: NSViewRepresentable {
    let visible: Bool
    func makeNSView(context: Context) -> WebHost.Container { WebHost.Container(visible: visible) }
    func updateNSView(_ v: WebHost.Container, context: Context) {}
}
#endif

/// Unsichtbarer Platz für den Browser (immer in der Hauptansicht).
struct HiddenBrowserSlot: View {
    var body: some View {
        WebSlot(visible: false)
            // Füllt das Fenster: gleiches Seitenverhältnis wie der Bildschirm, ohne die Fenstergröße festzulegen
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Sichtbarer Browser: legt sich bildschirmfüllend über OSKAR (kein Fenster/Sheet).
/// Zusehen, selbst anmelden, eingreifen – „Fertig“ oder Esc blendet ihn wieder aus.
struct BrowserOverlay: View {
    @State private var browser = OskarBrowser.shared
    @State private var address = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32) }
                    .buttonStyle(.plain)
                    .disabled(!browser.webView.canGoBack)
                    .accessibilityLabel("Zurück")
                TextField("Adresse oder Suche", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.webSearch)
                    #endif
                    .onSubmit(go)
                if browser.isLoading { ProgressView().controlSize(.small) }
                Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise").frame(width: 32, height: 32) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Neu laden")
                Button("Fertig") { close() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }

            WebSlot(visible: true)
                .ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear { address = browser.webView.url?.absoluteString ?? "" }
        .onChange(of: browser.url) { _, u in address = u?.absoluteString ?? address }
        #if os(macOS)
        .onExitCommand { close() }
        #endif
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.25)) { browser.showSheet = false }
    }

    private func go() {
        let s = address.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return }
        Task {
            if s.contains(".") && !s.contains(" ") {
                _ = await browser.run(action: "open", url: s, query: nil, target: nil, text: nil, submit: false)
            } else {
                _ = await browser.run(action: "search", url: nil, query: s, target: nil, text: nil, submit: false)
            }
        }
    }
}
