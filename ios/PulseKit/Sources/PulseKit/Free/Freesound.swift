import Foundation

/// A sound from Freesound.org. Only Creative Commons 0 (public domain) sounds are ever returned.
public struct FreesoundSound: Identifiable, Hashable, Sendable, Codable {
    public var id: Int
    public var name: String
    public var user: String
    public var duration: Double
    /// previews["preview-hq-mp3"]: streamable, and what gets downloaded for offline use.
    public var previewURL: URL
    public var tags: [String]
    public var rating: Double
    public var downloads: Int

    public init(id: Int, name: String, user: String, duration: Double, previewURL: URL, tags: [String], rating: Double, downloads: Int) {
        self.id = id; self.name = name; self.user = user; self.duration = duration
        self.previewURL = previewURL; self.tags = tags; self.rating = rating; self.downloads = downloads
    }

    /// "Heavy_Rain_on_roof_02.wav" -> "Heavy Rain on roof 02"
    public var displayName: String {
        let base = (name as NSString).deletingPathExtension
        let spaced = base.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return spaced.trimmingCharacters(in: .whitespaces).isEmpty ? name : spaced.trimmingCharacters(in: .whitespaces)
    }
}

/// Freesound REST API v2 (https://freesound.org/docs/api/). Needs a free API key:
///   1. Settings > Sounds > Freesound key (typed on the phone), or
///   2. the FREESOUND_API_KEY environment variable, or
///   3. FREESOUND_API_KEY baked in at build time (Info.plist "FreesoundAPIKey").
public enum Freesound {
    public static let keyDefaultsKey = "freesound.key"

    public enum Failure: Error, Sendable { case noKey, badKey, offline, busy, server(Int) }
    /// Settings › Sounds › Show Freesound sounds (on by default).
    public static let showDefaultsKey = "freesound.show"

    public static var apiKey: String? {
        let clean: (String?) -> String? = { s in
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("$(") else { return nil }
            return t
        }
        return clean(UserDefaults.standard.string(forKey: keyDefaultsKey))
            ?? clean(ProcessInfo.processInfo.environment["FREESOUND_API_KEY"])
            ?? clean(Bundle.main.object(forInfoDictionaryKey: "FreesoundAPIKey") as? String)
    }

    public static var hasKey: Bool { apiKey != nil }

    /// Text search, strictly `license:"Creative Commons 0"`, longest-lasting loops first unless you typed a search.
    public static func search(_ query: String, page: Int = 1, minSeconds: Int = 20, maxSeconds: Int? = nil, sort: String = "score",
                              tags: [String] = []) async throws -> [FreesoundSound] {
        guard let key = apiKey else { throw Failure.noKey }
        var filter = "license:\"Creative Commons 0\" duration:[\(minSeconds) TO \(maxSeconds.map(String.init) ?? "*")]"
        for t in tags { filter += " tag:\(t)" }
        var c = URLComponents(string: "https://freesound.org/apiv2/search/text/")!
        c.queryItems = [
            .init(name: "query", value: query),
            .init(name: "filter", value: filter),
            .init(name: "sort", value: sort),
            .init(name: "fields", value: "id,name,username,duration,previews,tags,avg_rating,num_downloads,license"),
            .init(name: "page_size", value: "40"),
            .init(name: "page", value: String(page)),
            .init(name: "token", value: key),
        ]
        guard let url = c.url else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("DaBarre/1.0 ( https://github.com/Frenchbear1/Da-Barre )", forHTTPHeaderField: "User-Agent")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { throw Failure.offline }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw Failure.badKey }
        if code == 429 { throw Failure.busy }
        if code != 200 { throw Failure.server(code) }
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = j["results"] as? [[String: Any]] else { return [] }
        return results.compactMap { r in
            // Belt and braces: never pass through anything that isn't CC0.
            guard let lic = r["license"] as? String, lic.contains("publicdomain/zero"),
                  let id = r["id"] as? Int,
                  let previews = r["previews"] as? [String: Any],
                  let hq = (previews["preview-hq-mp3"] as? String).flatMap(URL.init(string:)) else { return nil }
            return FreesoundSound(id: id, name: (r["name"] as? String) ?? "Sound", user: (r["username"] as? String) ?? "",
                                  duration: (r["duration"] as? Double) ?? 0, previewURL: hq, tags: (r["tags"] as? [String]) ?? [],
                                  rating: (r["avg_rating"] as? Double) ?? 0, downloads: (r["num_downloads"] as? Int) ?? 0)
        }
    }
}
