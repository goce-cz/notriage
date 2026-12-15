import Foundation

// Turns the model's text into AIInsights, defensively, and applies the rules that are enforced in code
// rather than trusted to the model.

/// Finds the JSON object in `text` (bare, fenced or surrounded by prose) and reads the three features
/// from it. Unknown keys and values of the wrong type are ignored. Throws `AIError.unparsableOutput`
/// when no JSON object can be found.
func parseModelOutput(_ text: String) throws -> RawInsights {
    guard let object = firstJSONObject(in: text) else {
        throw AIError.unparsableOutput(String(text.prefix(300)))
    }
    var raw = RawInsights()
    for (k, v) in object {
        switch normalizeField(k) {
        case "starthere":
            let lines: [Any] = (v as? [Any]) ?? []
            for case let line as [String: Any] in lines {
                guard let t = line["text"] as? String else { continue }
                let keys: [String]
                if let ks = line["keys"] as? [Any] { keys = ks.compactMap { $0 as? String } }
                else if let k1 = line["keys"] as? String { keys = [k1] }
                else if let k1 = line["key"] as? String { keys = [k1] }
                else { keys = [] }
                raw.startHere.append(StartHereLine(text: t, keys: keys))
            }
        case "summaries", "entrysummaries":
            raw.summaries = stringMap(v, valueField: ["summary", "text"])
        case "setaside":
            raw.setAside = stringMap(v, valueField: ["reason", "text"])
        case "banner", "notification":
            if let d = v as? [String: Any] {
                raw.banner = (d["title"] as? String ?? "", d["body"] as? String ?? "")
            }
        default:
            continue
        }
    }
    return raw
}

struct RawInsights: Equatable {
    var startHere: [StartHereLine] = []
    var summaries: [(String, String)] = []
    var setAside: [(String, String)] = []
    /// Title and body as written (uncleaned).
    var banner: (title: String, body: String)?
    static func == (a: RawInsights, b: RawInsights) -> Bool {
        a.banner?.title == b.banner?.title && a.banner?.body == b.banner?.body && a.startHere == b.startHere && a.summaries.map { $0.0 + "\u{0}" + $0.1 } == b.summaries.map { $0.0 + "\u{0}" + $0.1 }
            && a.setAside.map { $0.0 + "\u{0}" + $0.1 } == b.setAside.map { $0.0 + "\u{0}" + $0.1 }
    }
}

private func normalizeField(_ k: String) -> String {
    k.lowercased().filter { $0.isLetter }
}

/// {"key": "text"} or [{"key": ..., "reason"/"summary": ...}], ignoring anything else.
private func stringMap(_ v: Any, valueField: [String]) -> [(String, String)] {
    if let dict = v as? [String: Any] {
        return dict.keys.sorted().compactMap { k in (dict[k] as? String).map { (k, $0) } }
    }
    if let list = v as? [Any] {
        return list.compactMap { el in
            guard let d = el as? [String: Any], let k = d["key"] as? String else { return nil }
            for f in valueField { if let t = d[f] as? String { return (k, t) } }
            return nil
        }
    }
    return []
}

/// The first balanced `{...}` in `text` that parses as a JSON object.
func firstJSONObject(in text: String) -> [String: Any]? {
    let chars = Array(text.utf8)
    var start = 0
    while start < chars.count {
        guard let open = chars[start...].firstIndex(of: UInt8(ascii: "{")) else { return nil }
        var depth = 0, inString = false, escaped = false
        var end: Int?
        for i in open..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == UInt8(ascii: "\\") { escaped = true } else if c == UInt8(ascii: "\"") { inString = false }
                continue
            }
            if c == UInt8(ascii: "\"") { inString = true }
            else if c == UInt8(ascii: "{") { depth += 1 }
            else if c == UInt8(ascii: "}") { depth -= 1; if depth == 0 { end = i; break } }
        }
        if let end, let obj = try? JSONSerialization.jsonObject(with: Data(chars[open...end])) as? [String: Any] {
            return obj
        }
        start = open + 1
    }
    return nil
}

/// Normalizes a key the model wrote ("Owner/Repo#12", "owner/repo #12", "[owner/repo#12]") to itemKey form.
func normalizeEntryKey(_ k: String) -> String {
    var t = k.trimmingCharacters(in: .whitespacesAndNewlines)
    t = t.trimmingCharacters(in: CharacterSet(charactersIn: "[]`\"'"))
    t = t.replacingOccurrences(of: " #", with: "#").replacingOccurrences(of: " ", with: "")
    return t.lowercased()
}

/// Applies the rules enforced in code:
/// - only visible keys; start-here lines without any are dropped;
/// - a line touching a stack covers the whole stack (visible keys, bottom first) followed by its other keys;
///   a later line touching a stack (or first key) already covered is dropped; at most 3 lines;
/// - summaries only for long threads, one per key;
/// - set-aside: visible keys with a reason, once each, never an entry used in start-here. Otherwise the model's list is
///   taken as returned (the prompt asks it to leave direct requests and questions to the viewer alone).
func applyGuardRails(_ raw: RawInsights, prompt: AIPrompt, generatedAt: Date) -> AIInsights {
    let visible = Set(prompt.visibleKeys)
    var stackIndex: [String: Int] = [:]
    for (i, keys) in prompt.stackKeys.enumerated() { for k in keys { stackIndex[k] = i } }

    var lines: [StartHereLine] = []
    var coveredStacks = Set<Int>()
    var coveredKeys = Set<String>()
    if prompt.features.startHere {
        for line in raw.startHere {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-•* "))
            guard !text.isEmpty else { continue }
            var keys: [String] = []
            for k in line.keys.map(normalizeEntryKey) where visible.contains(k) && !keys.contains(k) { keys.append(k) }
            guard !keys.isEmpty else { continue }
            let stacksTouched = keys.compactMap { stackIndex[$0] }
            if stacksTouched.contains(where: { coveredStacks.contains($0) }) { continue }
            if coveredKeys.contains(keys[0]) { continue }
            var merged: [String] = []
            for s in stacksTouched where !merged.contains(prompt.stackKeys[s][0]) { merged += prompt.stackKeys[s] }
            for k in keys where !merged.contains(k) { merged.append(k) }
            coveredStacks.formUnion(stacksTouched)
            coveredKeys.formUnion(merged)
            lines.append(StartHereLine(text: text, keys: merged))
            if lines.count == 3 { break }
        }
    }

    var summaries: [String: String] = [:]
    if prompt.features.summaries {
        for (k0, t) in raw.summaries {
            let k = normalizeEntryKey(k0)
            let text = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard prompt.longThreadKeys.contains(k), !text.isEmpty, summaries[k] == nil else { continue }
            summaries[k] = text
        }
    }

    var setAside: [String: String] = [:]
    if prompt.features.setAside {
        for (k0, t) in raw.setAside {
            let k = normalizeEntryKey(k0)
            let reason = t.trimmingCharacters(in: .whitespacesAndNewlines)
            guard visible.contains(k), !coveredKeys.contains(k), !reason.isEmpty, setAside[k] == nil else { continue }
            setAside[k] = reason
        }
    }
    // Banner: only when the feature is on and there were new events; cleaned and clamped; dropped when the title is
    // empty after cleaning. `bannerFor` records which events it was asked for, so it is never used for others.
    var banner: AIBanner?
    if prompt.features.banner, !prompt.bannerSignature.isEmpty, let b = raw.banner {
        let title = cleanBannerText(b.title, limit: aiBannerTitleLimit)
        let body = cleanBannerText(b.body, limit: aiBannerBodyLimit)
        if !title.isEmpty { banner = AIBanner(title: title, body: body) }
    }
    return AIInsights(startHere: lines, entrySummaries: summaries, setAside: setAside, generatedAt: generatedAt,
                      banner: banner, bannerFor: prompt.features.banner ? prompt.bannerSignature : nil)
}

/// Model-written notification text made safe to show: one line, no control or invisible format characters (newlines,
/// bidi overrides, zero-width), no Markdown emphasis or code marks, no list or heading marker, no wrapping quotes,
/// whitespace collapsed, cut to `limit` characters at a word boundary with an ellipsis.
func cleanBannerText(_ s: String, limit: Int) -> String {
    var scalars = String.UnicodeScalarView()
    for u in s.unicodeScalars {
        switch u.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
        case .format: continue
        default: scalars.append(u)
        }
    }
    var t = String(scalars)
    for mark in ["**", "__", "`", "~~"] { t = t.replacingOccurrences(of: mark, with: "") }
    t = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    t = t.replacingOccurrences(of: "^(#{1,6}|[-*•])\\s+", with: "", options: .regularExpression)
    let quotes = CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}")
    if let f = t.unicodeScalars.first, let l = t.unicodeScalars.last, t.count >= 2, quotes.contains(f), quotes.contains(l) {
        t = String(t.dropFirst().dropLast())
    }
    t = t.trimmingCharacters(in: .whitespaces)
    guard t.count > limit else { return t }
    let cut = String(t.prefix(limit - 1))
    let atWord = cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? cut
    let base = atWord.count >= limit / 2 ? atWord : cut
    return base.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-\u{2013}\u{2014}")) + "\u{2026}"
}
