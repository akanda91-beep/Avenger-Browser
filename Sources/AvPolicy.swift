import Foundation

enum AvPolicy {
    static func favorite(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8192,
              !value.contains(where: { $0.isWhitespace }), !value.contains("\\") else { return nil }
        let raw = value.contains("://") ? value : "https://" + value
        guard let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(),
              ["http", "https"].contains(scheme), parts.user == nil, parts.password == nil,
              let host = parts.host, !host.isEmpty, !host.contains(".."), !host.hasPrefix("."),
              (1...65535).contains(parts.port ?? 443), let url = parts.url, url.host != nil else { return nil }
        return url.absoluteString
    }

    static func suggests(_ text: String) -> Bool {
        // Only short natural-language searches are eligible. Never send URLs,
        // identifiers with punctuation, long tokens, or pasted query strings.
        guard !text.isEmpty, text.count <= 96,
              text.allSatisfy({ $0.isLetter || $0 == " " }),
              text.lowercased() != "localhost" else { return false }
        return text.split(separator: " ").allSatisfy { $0.count <= 24 }
    }

    static func completeRange(_ header: String?, offset: Int64, length: Int64) -> Int64? {
        guard let header, offset >= 0 else { return nil }
        let parts = header.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let total = Int64(parts[1]), total > offset,
              header.lowercased() == "bytes \(offset)-\(total - 1)/\(total)",
              length < 0 || length == total - offset else { return nil }
        return total
    }
}
