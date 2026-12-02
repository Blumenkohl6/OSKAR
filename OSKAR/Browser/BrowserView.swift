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
            web.frame = target.bounds.isEmpty ? CGRect(x: 0, y: 0, width: 390, height: 844) : target.bounds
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
            .frame(width: 390, height: 844)
            .opacity(0.001)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Sichtbarer Browser: zusehen, selbst anmelden, eingreifen.
struct BrowserSheet: View {
    @State private var browser = OskarBrowser.shared
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

    var body: some View {
        NavigationStack {
            WebSlot(visible: true)
                .ignoresSafeArea(edges: .bottom)
                .safeAreaInset(edge: .top) {
                    HStack(spacing: 10) {
                        Button { browser.webView.goBack() } label: { Image(systemName: "chevron.left") }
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
                        Button { browser.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                            .accessibilityLabel("Neu laden")
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.bar)
                }
                .navigationTitle(browser.title.isEmpty ? "OSKAR-Browser" : browser.title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                #if os(iOS)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Fertig") { dismiss() } }
                }
                #endif
                .macSheetBar(browser.title.isEmpty ? "OSKAR-Browser" : browser.title) { dismiss() }
                .onAppear { address = browser.webView.url?.absoluteString ?? "" }
                .onChange(of: browser.url) { _, u in address = u?.absoluteString ?? address }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 640)
        #endif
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
