import Foundation

/// Finds a Gemini API key without ever logging it.
/// Order: environment → `agent.credentialsFile` default → `.env` next to the app
/// (or the file its OPENDIVE_CREDENTIALS_FILE points at).
public enum Credentials {
    static let names = ["GEMINI_API_KEY", "GOOGLE_API_KEY"]

    public static func geminiKey(searchFrom start: URL = Bundle.main.bundleURL) -> String? {
        let env = ProcessInfo.processInfo.environment
        for n in names { if let v = env[n], !v.isEmpty { return v } }
        var files: [URL] = []
        if let path = UserDefaults.standard.string(forKey: "agent.credentialsFile") { files.append(URL(fileURLWithPath: path)) }
        // Walk up from the app bundle looking for a project .env.
        var dir = start.deletingLastPathComponent()
        for _ in 0..<4 {
            let dotenv = dir.appendingPathComponent(".env")
            if FileManager.default.fileExists(atPath: dotenv.path) {
                if let pointer = read(dotenv)["OPENDIVE_CREDENTIALS_FILE"] {
                    files.append(URL(fileURLWithPath: (pointer as NSString).expandingTildeInPath))
                }
                files.append(dotenv)
            }
            dir = dir.deletingLastPathComponent()
        }
        for file in files {
            let values = read(file)
            for n in names { if let v = values[n], !v.isEmpty { return v } }
        }
        return nil
    }

    public static func read(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            var key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            if key.hasPrefix("export ") { key = String(key.dropFirst(7)) }
            var value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let f = value.first, f == "\"" || f == "'", value.last == f { value = String(value.dropFirst().dropLast()) }
            out[key] = value
        }
        return out
    }
}
