import Foundation
import CryptoKit
import CommonCrypto
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

/// Profil exportieren/importieren: alle Einstellungen, Persönlichkeit, Notizen, Wecker – und auf Wunsch die
/// Geheimnisse (API-Schlüssel). Die Datei ist immer mit einem Passwort verschlüsselt (PBKDF2 + AES-GCM),
/// damit Schlüssel nie im Klartext herumliegen.
enum ProfileTransfer {
    struct Options {
        var secrets = true
        var spotifyLogin = false
    }

    struct Summary {
        var settings = 0
        var secrets = 0
        var created: Date?
        var device = ""
    }

    enum TransferError: LocalizedError {
        case wrongPassword, notAProfile, tooNew
        var errorDescription: String? {
            switch self {
            case .wrongPassword: "Falsches Passwort – oder die Datei ist beschädigt."
            case .notAProfile: "Das ist keine OSKAR-Profildatei."
            case .tooNew: "Diese Profildatei stammt aus einer neueren OSKAR-Version."
            }
        }
    }

    /// API-Schlüssel und Zugangsdaten (Keychain).
    static let secretKeys = ["anthropicKey", "kitToolboxKey", "spotifyClientId", "spotifyClientSecret"]
    /// Spotify-Anmeldung: nur zum Umziehen – Spotify erneuert den Token beim Benutzen, dann ist ein Gerät abgemeldet.
    static let loginKeys = ["spotifyRefreshToken"]

    /// Gerätebezogenes oder Zwischengespeichertes wird nicht übertragen.
    private static let skipKeys: Set<String> = [
        "songMoods3", "songMoods4", "safeWakeLog", "lastSafeWake", "pendingSafeWakeSong", "pendingSafeWakeSongKind",
        "pendingSafeWake", "safeWakeFallbackID", "personaVersion", "lastLocation", "safeWakeAlarmID",
    ]
    private static let skipPrefixes = ["Apple", "NS", "com.apple", "AK", "WebKit", "PK", "INNext", "CK", "MSV", "_", "oskarTest"]

    private static let iterations: UInt32 = 210_000
    private static let format = "oskar-profile"

    // MARK: Export

    static func export(password: String, options: Options) throws -> Data {
        var defaults: [String: Any] = [:]
        let domain = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        for (k, v) in domain where !skipKeys.contains(k) && !skipPrefixes.contains(where: { k.hasPrefix($0) }) {
            defaults[k] = v
        }
        var secrets: [String: String] = [:]
        let keys = (options.secrets ? secretKeys : []) + (options.spotifyLogin ? loginKeys : [])
        for k in keys { let v = Keychain.get(k); if !v.isEmpty { secrets[k] = v } }

        let payload: [String: Any] = [
            "version": 1,
            "created": Date(),
            "device": deviceName,
            "defaults": defaults,
            "secrets": secrets,
        ]
        let plain = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)

        var salt = Data(count: 16)
        _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        let key = try deriveKey(password, salt: salt)
        let sealed = try AES.GCM.seal(plain, using: key).combined!
        let container: [String: Any] = [
            "format": format, "version": 1, "kdf": "pbkdf2-sha256", "iterations": Int(iterations),
            "salt": salt.base64EncodedString(), "data": sealed.base64EncodedString(),
        ]
        return try JSONSerialization.data(withJSONObject: container, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: Import

    @MainActor
    static func importProfile(_ file: Data, password: String) async throws -> Summary {
        guard let c = try? JSONSerialization.jsonObject(with: file) as? [String: Any], c["format"] as? String == format,
              let saltB64 = c["salt"] as? String, let salt = Data(base64Encoded: saltB64),
              let dataB64 = c["data"] as? String, let sealed = Data(base64Encoded: dataB64) else { throw TransferError.notAProfile }
        guard (c["version"] as? Int ?? 1) <= 1 else { throw TransferError.tooNew }
        let iters = UInt32(c["iterations"] as? Int ?? Int(iterations))
        let key = try deriveKey(password, salt: salt, iterations: iters)
        guard let box = try? AES.GCM.SealedBox(combined: sealed), let plain = try? AES.GCM.open(box, using: key) else {
            throw TransferError.wrongPassword
        }
        guard let payload = try PropertyListSerialization.propertyList(from: plain, format: nil) as? [String: Any] else {
            throw TransferError.notAProfile
        }
        var summary = Summary(created: payload["created"] as? Date, device: payload["device"] as? String ?? "")
        let d = UserDefaults.standard
        for (k, v) in payload["defaults"] as? [String: Any] ?? [:] where !skipKeys.contains(k) {
            d.set(v, forKey: k); summary.settings += 1
        }
        for (k, v) in payload["secrets"] as? [String: String] ?? [:] where (secretKeys + loginKeys).contains(k) {
            Keychain.set(k, v); summary.secrets += 1
        }
        // Laufende Teile auf den neuen Stand bringen
        Prefs.personaVersion += 1
        AlarmStore.shared.reload()
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) { await MorningAlarmScheduler.rescheduleAll() }
        #endif
        return summary
    }

    // MARK: Schlüssel

    private static func deriveKey(_ password: String, salt: Data, iterations: UInt32 = iterations) throws -> SymmetricKey {
        var out = Data(count: 32)
        let pw = Array(password.utf8)
        let status = out.withUnsafeMutableBytes { outPtr in
            salt.withUnsafeBytes { saltPtr in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     pw.map { Int8(bitPattern: $0) }, pw.count,
                                     saltPtr.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                                     outPtr.bindMemory(to: UInt8.self).baseAddress, 32)
            }
        }
        guard status == kCCSuccess else { throw TransferError.wrongPassword }
        return SymmetricKey(data: out)
    }

    private static var deviceName: String {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }
}

/// Datei-Hülle für den Export-Dialog.
struct ProfileFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
