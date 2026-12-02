import SwiftUI

extension View {
    /// macOS: Sheets bekommen eine eigene, immer sichtbare Kopfzeile mit „Fertig“ – Toolbar-Knöpfe in Sheets
    /// erscheinen dort oft nicht, und ein Klick neben das Sheet schließt es auf dem Mac nicht.
    /// Esc schließt bzw. bricht ab. Auf iPhone/iPad ändert sich nichts.
    @ViewBuilder
    func macSheetBar(_ title: String, doneLabel: String = "Fertig", doneDisabled: Bool = false,
                     cancel: (() -> Void)? = nil, done: @escaping () -> Void) -> some View {
        #if os(macOS)
        self.safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 12) {
                if let cancel {
                    Button("Abbrechen", action: cancel).keyboardShortcut(.cancelAction)
                }
                Spacer()
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                if cancel == nil {
                    Button(doneLabel, action: done)
                        .keyboardShortcut(.cancelAction) // Esc schließt
                        .buttonStyle(.borderedProminent)
                        .disabled(doneDisabled)
                } else {
                    Button(doneLabel, action: done)
                        .buttonStyle(.borderedProminent)
                        .disabled(doneDisabled)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: .bottom) { Divider() }
        }
        .onExitCommand { (cancel ?? done)() }
        #else
        self
        #endif
    }
}
