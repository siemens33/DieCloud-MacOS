import WebKit

/// DieCloud — блокировка рекламы на трёх уровнях.
/// 1. Network: WKContentRuleList (adblock-rules.json, V9)
/// 2. Cosmetic CSS + DOM removal: theme-engine.js (selectors.ads)
/// 3. Audio: пропуск/мут first-party прероллов в JS
enum AdBlockService {
    private static let rules = encodedRules()
    private static let ruleListIdentifier: String = {
        let hash = rules.utf8.reduce(into: UInt64(5381)) { $0 = $0 &* 33 &+ UInt64($1) }
        return "DieCloudeAdBlock_\(hash)"
    }()

    /// Загружает JSON-правила из бандла (Resources/adblock-rules.json),
    /// fallback — минимальный встроенный набор чтобы noAds не молчал.
    static func encodedRules() -> String {
        if let url = Bundle.main.url(forResource: "adblock-rules", withExtension: "json"),
           let text = try? String(contentsOf: url, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        // Fallback без дизъюнкций (WebKit их не поддерживает — из-за этого молчал V6)
        return #"[{"trigger":{"url-filter":".*doubleclick\\.net.*","load-type":["third-party"],"resource-type":["document","image","style-sheet","script","font","media","raw","popup"]},"action":{"type":"block"}},{"trigger":{"url-filter":".*googlesyndication\\.com.*","load-type":["third-party"],"resource-type":["document","image","style-sheet","script","font","media","raw","popup"]},"action":{"type":"block"}},{"trigger":{"url-filter":".*soundcloud\\.com.*upsell.*","resource-type":["script","media","raw","image"]},"action":{"type":"block"}}]"#
    }

    static func compile(completion: @escaping (WKContentRuleList?) -> Void) {
        guard let store = WKContentRuleListStore.default() else {
            completion(nil)
            return
        }
        // Сначала кэш WebKit — compileContentRuleList на каждом запуске греет CPU.
        store.lookUpContentRuleList(forIdentifier: ruleListIdentifier) { existing, _ in
            if let existing {
                completion(existing)
                return
            }
            store.compileContentRuleList(
                forIdentifier: ruleListIdentifier,
                encodedContentRuleList: rules
            ) { list, error in
                if let error {
                    NSLog("DieCloud ad-block error: \(error)")
                    completion(nil)
                    return
                }
                completion(list)
            }
        }
    }
}
