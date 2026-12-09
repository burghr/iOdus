import Foundation

/// A newer Store package of an installed game.
struct GameUpdate: Equatable, Sendable {
    let version: String
    let installed: String
}

/// The answer of `xodus-cli package-versions`.
struct PackageVersions: Decodable {
    struct Package: Decodable {
        let productId: String
        let version: String
    }
    struct Failure: Decodable {
        let productId: String
        let error: String
    }
    let schema: Int
    let packages: [Package]
    let failed: [Failure]
}

/// Compares the version of an installed game with the version of its Store package.
/// The public Store catalog has no version, and its dates also change when only the
/// Store page changes, so the version comes from the package service.
enum GameUpdateChecker {
    struct Result: Equatable {
        var updates: [String: GameUpdate] = [:]
        /// The games that have the newest package.
        var current: Set<String> = []
        /// The games without an answer. Their state is unknown, not "up to date".
        var failed: [String: String] = [:]
    }

    /// A version of four numbers, for example 1.18.19068.0.
    static func parse(_ text: String?) -> [Int]? {
        guard let parts = text?.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false),
              parts.count == 4 else { return nil }
        let numbers = parts.compactMap { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        return numbers.count == 4 ? numbers : nil
    }

    static func isNewer(_ version: String, than installed: String) -> Bool {
        guard let new = parse(version), let old = parse(installed) else { return false }
        return old.lexicographicallyPrecedes(new)
    }

    /// The version in the game folder, or the package version of the last update when that is
    /// newer: a game can keep an old number in its MicrosoftGame.Config.
    static func installedVersion(config: String?, recorded: String?) -> String? {
        guard parse(config) != nil else { return parse(recorded) == nil ? nil : recorded }
        if let config, let recorded, isNewer(recorded, than: config) { return recorded }
        return config
    }

    /// `installed` has the version of each game that was checked.
    static func compare(installed: [String: String], latest: PackageVersions) -> Result {
        var result = Result()
        for (id, version) in installed {
            if let package = latest.packages.first(where: { $0.productId == id }), parse(package.version) != nil {
                if isNewer(package.version, than: version) {
                    result.updates[id] = GameUpdate(version: package.version, installed: version)
                } else {
                    result.current.insert(id)
                }
            } else {
                result.failed[id] = latest.failed.first { $0.productId == id }?.error ?? "The Store gave no version."
            }
        }
        return result
    }
}

/// What the backend keeps in a game folder for an update.
enum UpdateFiles {
    /// The data of the installed package. With it, the backend downloads only the changed parts,
    /// and prepares each file before it replaces the old one.
    static func hasPackageData(_ folder: String) -> Bool {
        FileManager.default.fileExists(atPath: folder + "/.xodus-streaming.msixvc")
    }

    /// The update replaced some files, but not all. The game cannot start until the update is complete.
    static func isIncomplete(_ folder: String) -> Bool {
        FileManager.default.fileExists(atPath: folder + "/.nexus-update-incomplete-v1")
    }
}

extension XodusCLI {
    /// The versions of the current Store packages. It needs the sign-in and downloads nothing.
    func packageVersions(_ ids: [String], market: String) async throws -> PackageVersions {
        let versions = try await json(PackageVersions.self, ["package-versions"] + ids + ["--market", market], timeout: 120)
        guard versions.schema == 1 else { throw BackendError.invalidResponse("The Store package versions are not readable.") }
        return versions
    }
}
