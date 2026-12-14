import Foundation

nonisolated enum GitConfigError: Error {
    case fileNotFound, parsing
}

nonisolated final class GitConfig: Sendable {
    let repoRootPath: URL
    let path: String
    private let configDictionary: [String: [String: String]]

    /// Fails when the file can't be read, so a folder without `.git/config` is no repository.
    init?(atPath path: String) {
        guard let configDictionary = Self.parseData(atPath: path) else { return nil }
        self.path = path
        self.repoRootPath = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent()
        self.configDictionary = configDictionary
    }

    // MARK: STATIC

    public static func parse(from path: String, completion: @escaping (Result<GitConfig, GitConfigError>) -> Void) {
        let saferPath = path.replacingOccurrences(of: "%20", with: " ")

        // Prüfen, ob die Datei existiert
        guard FileManager.default.fileExists(atPath: saferPath) else {
            completion(.failure(GitConfigError.fileNotFound))
            return
        }

        if let gitConfig = GitConfig(atPath: saferPath) {
            completion(.success(gitConfig))
        } else {
            completion(.failure(GitConfigError.parsing))
        }
    }

    // MARK: PUBLIC

    public func show() {
        print("GitConfig: \(configDictionary)")
    }

    public func getContent() -> [String: [String: String]] {
        return configDictionary
    }

    public func getValue(forKey key: String) -> [String: String]? {
        if let valueDictionary = configDictionary[key] {
            return valueDictionary
        }
        return nil
    }

    public func forEach(_ body: (String, [String: String]) -> Void) {
        for (section, sectionData) in configDictionary {
            body(section, sectionData)
        }
    }

    public func prettyPrint() {
        forEach { section, map in
            print("[\(section)]")
            for (key, value) in map {
                print("\t\(key) : \(value)")
            }
        }
    }

    public static func getFailureDescription(_ error: GitConfigError) -> String {
        switch error {
        case .fileNotFound:
            return "File could not be found."
        case .parsing:
            return "File content cannot be parsed."
        }
    }

    public func getOriginURL() -> URL? {
        if let remoteUrl = configDictionary[#"remote "origin""#]?["url"] {
            return URL(string: remoteUrl)
        }
        return nil
    }

    public func getOriginURL() -> String? {
        return getOriginURL()?.lastPathComponent
    }

    public func getRepoName() -> String? {
        return getOriginURL()?.absoluteString
    }

    public func getRepoRootPath() -> URL {
        return repoRootPath
    }

    // MARK: PRIVATE

    private static func readFile(atPath path: String) -> String? {
        do {
            let contents = try String(contentsOfFile: path, encoding: .utf8)
            return contents
        } catch {
            print("Error reading file: \(error)")
            return nil
        }
    }

    private static func parseData(atPath path: String) -> [String: [String: String]]? {
        guard let configData = readFile(atPath: path) else { return nil }
        var configDictionary: [String: [String: String]] = [:]
        var currentSection: String?

        for line in configData.components(separatedBy: "\n") {
            if line.hasPrefix("["), line.hasSuffix("]") {
                let section = parseSectionHeader(line)
                currentSection = section
                configDictionary[section] = [:]
            } else if let section = currentSection, let (key, value) = parseKeyValue(line) {
                configDictionary[section, default: [:]][key] = value
            }
        }
        return configDictionary
    }

    private static func parseSectionHeader(_ line: String) -> String {
        let section = line.trimmingCharacters(in: .whitespaces)
        return String(section.dropFirst().dropLast())
    }

    /// `key = value`, split at the first `=`: values may contain more (`lg = log --format=%h`).
    private static func parseKeyValue(_ line: String) -> (String, String)? {
        guard let separator = line.firstIndex(of: "=") else { return nil }
        let key = line[..<separator].trimmingCharacters(in: .whitespaces)
        let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        return key.isEmpty ? nil : (key, value)
    }
}
