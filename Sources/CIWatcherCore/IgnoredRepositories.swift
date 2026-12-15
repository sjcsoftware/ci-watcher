import Foundation

public struct IgnoredRepositories: Sendable {
    public static let currentUser = IgnoredRepositories(directory: URL.homeDirectory
        .appending(path: "Library/Application Support/com.sjcsoftware.ci-watcher/ignored-repositories"))

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public var names: Set<String> {
        let markers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(markers.map { $0.replacingOccurrences(of: "+", with: "/") })
    }

    @discardableResult
    public func setIgnored(_ ignored: Bool, repository: String) throws -> String {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        let ownerCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        let repositoryCharacters = ownerCharacters.union(CharacterSet(charactersIn: "."))
        guard parts.count == 2,
              !parts[0].isEmpty, !parts[1].isEmpty, parts[1] != ".", parts[1] != "..",
              parts[0].unicodeScalars.allSatisfy(ownerCharacters.contains),
              parts[1].unicodeScalars.allSatisfy(repositoryCharacters.contains)
        else { throw InvalidRepository() }

        let name = repository.lowercased()
        // Each repository has its own marker so concurrent commands never rewrite a shared list.
        let marker = directory.appending(path: name.replacingOccurrences(of: "/", with: "+"))
        if ignored {
            try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
        } else {
            do {
                try FileManager.default.removeItem(at: marker)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // The repository is already allowed.
            }
        }
        return name
    }

    public struct InvalidRepository: LocalizedError {
        public var errorDescription: String? { "Use a GitHub repository name in owner/repo format." }
    }
}
