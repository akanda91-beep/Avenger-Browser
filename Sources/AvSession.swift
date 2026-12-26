import Foundation

// Only normal tabs enter this archive. Never persist WebKit state, page content or previews.
struct AvSession: Codable {
    struct Page: Codable {
        let address: String
        let title: String
        let offset: Double

        var url: URL? {
            guard let url = URL(string: address),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
            return url
        }
    }

    let pages: [Page]
    let selected: Int
    let mobile: Bool
    private static let key = "av_normal_session_v1"

    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    static func read() -> AvSession? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let session = try? JSONDecoder().decode(Self.self, from: data),
              session.pages.indices.contains(session.selected) else { return nil }
        return session
    }

    func save() {
        guard pages.indices.contains(selected), let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
