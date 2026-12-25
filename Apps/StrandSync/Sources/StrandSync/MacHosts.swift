import Foundation

/// Where the phone looks for its paired Mac. Routers hand out addresses for hours at a time, so the saved one goes stale;
/// the Mac's local (`.local`) name does not. A host here is only a place to try: the handshake still accepts nothing but
/// the paired Mac's key.
public enum MacHosts {
    /// The hosts to try, in order: the saved one, the name the Mac last sent, then the name macOS would derive from the
    /// computer name exchanged at pairing (for a Mac that has not sent one yet).
    public static func candidates(saved: String, learned: String?, pairedNames: [String]) -> [String] {
        var out: [String] = []
        let all = [saved.trimmingCharacters(in: .whitespaces), learned.flatMap(valid) ?? ""] + pairedNames.map { localName($0) ?? "" }
        for h in all where !h.isEmpty && !out.contains(where: { $0.caseInsensitiveCompare(h) == .orderedSame }) { out.append(h) }
        return out
    }

    /// "Sam’s MacBook Pro" → "Sams-MacBook-Pro.local", macOS's default for a computer name.
    static func localName(_ computerName: String) -> String? {
        let plain = computerName.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .filter { !"'’‘".contains($0) }
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return valid(words.joined(separator: "-") + ".local")
    }

    /// `name` if it is a plain `.local` host name, so a message can never point the phone outside the local network.
    static func valid(_ name: String) -> String? {
        guard name.lowercased().hasSuffix(".local") else { return nil }
        let label = name.dropLast(6)
        guard (1...63).contains(label.count), label.first != "-", label.last != "-",
              label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else { return nil }
        return name
    }
}
