import Foundation
import Security

/// Small Keychain wrapper for secrets (Hugging Face token, Civitai API key). They are never
/// written to plain files or UserDefaults.
enum Keychain {
    private static let service = "MaceItAI.tokens"

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    /// Saves (or removes, for nil / empty) a secret.
    static func set(_ key: String, _ value: String?) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
              let data = v.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Logins for downloads: the Hugging Face token and the Civitai API key (Settings › Models).
/// Added to each request when it's made, never stored in the download list.
enum LinkAuth {
    static let hfKey = "hf.token"
    static let civitaiKey = "civitai.key"
    static let hf = "hf"
    static let civitai = "civitai"

    static var hfToken: String? { nonEmpty(Keychain.get(hfKey)) }
    static var civitaiToken: String? { nonEmpty(Keychain.get(civitaiKey)) }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// A request for `url` with the right login (if one is saved).
    static func request(_ url: URL, auth: String?, timeout: TimeInterval = 60) -> URLRequest {
        var target = url
        var token: String? = nil
        switch auth {
        case hf?:
            token = hfToken
        case civitai?:
            token = civitaiToken
            // Civitai's documented way: ?token=… (it survives the redirect to the file server).
            if let t = token, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
               !(parts.queryItems ?? []).contains(where: { $0.name == "token" }) {
                parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "token", value: t)]
                if let u = parts.url { target = u }
            }
        default:
            break
        }
        var request = URLRequest(url: target, timeoutInterval: timeout)
        request.setValue("MaceItAI/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        if let t = token { request.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        return request
    }

    /// The message for a 401 / 403 answer.
    static func deniedMessage(host: String?) -> String {
        if (host ?? "").contains("civitai") {
            return "This download needs you to be logged in to Civitai. Add your Civitai API key in Settings › Models, then try again."
        }
        return "This model needs you to accept its license on huggingface.co, then add your token in Settings › Models."
    }
}
