import Foundation

/// Optional web inspiration for the character writer (Brave Search API): 1–2 searches built
/// from the idea / starter; the top titles and snippets go to the model. No key → skipped.
enum WebIdeas {
    static let braveKeyName = "brave.apiKey"

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "web.characterIdeas") }
        set { UserDefaults.standard.set(newValue, forKey: "web.characterIdeas") }
    }

    /// Lines of inspiration (nil = not used: no key, switched off or nothing came back).
    static func search(_ queries: [String]) async -> [String]? {
        guard enabled, let key = Keychain.get(braveKeyName), !key.isEmpty else { return nil }
        var lines: [String] = []
        for q in queries.prefix(2) {
            let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
            guard let url = URL(string: "https://api.search.brave.com/res/v1/web/search?q=\(encoded)&count=5") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(key, forHTTPHeaderField: "X-Subscription-Token")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let results = (obj["web"] as? [String: Any])?["results"] as? [[String: Any]] else { continue }
            for r in results.prefix(4) {
                let title = (r["title"] as? String) ?? ""
                let text = ((r["description"] as? String) ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                lines.append("- " + title + ": " + String(text.prefix(220)))
            }
        }
        return lines.isEmpty ? nil : lines
    }
}
