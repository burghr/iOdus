import Foundation

struct GameUpdate: Equatable, Sendable {
    let choice: InstallChoice
    let packageId: String?
    let wuBundleId: String?
    let lastModified: Date?

    var fingerprint: String {
        [
            choice.contentId,
            packageId ?? "",
            wuBundleId ?? "",
            lastModified.map { String(Int64($0.timeIntervalSince1970)) } ?? "",
        ].joined(separator: "|")
    }
}

/// Compares locally installed game packages against the current Microsoft Store
/// package from `xodus-cli resolve-package` and DisplayCatalog metadata.
/// Microsoft Store can publish an updated MSIXVC build while keeping the same
/// `ContentId` (updating `PackageId`, `FulfillmentData.WuBundleId`, and `LastModifiedDate`),
/// so we check all of those signals.
enum GameUpdateChecker {
    /// Returns true when both content IDs are known and differ (case-insensitively).
    static func isUpdateAvailable(installedContentId: String, latestContentId: String) -> Bool {
        let installed = installedContentId.trimmingCharacters(in: .whitespacesAndNewlines)
        let latest = latestContentId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !installed.isEmpty, !latest.isEmpty else { return false }
        return installed.caseInsensitiveCompare(latest) != .orderedSame
    }

    /// Returns true when the Store package differs from the local install by `contentId`,
    /// `packageId`, `wuBundleId`, or (when package IDs were not yet recorded) `lastModified > installedAt`.
    static func isUpdateAvailable(
        install: InstalledGame,
        latestContentId: String,
        storeMeta: StorePackageMetadata?
    ) -> Bool {
        if isUpdateAvailable(installedContentId: install.contentId, latestContentId: latestContentId) {
            return true
        }
        guard let meta = storeMeta else { return false }
        if differs(install.packageId, meta.packageId) || differs(install.wuBundleId, meta.wuBundleId) {
            return true
        }
        // Existing installs recorded before `packageId`/`wuBundleId` tracking fall back to
        // comparing Store `LastModifiedDate` against `installedAt`.
        let hasPackageIDs = !(install.packageId ?? "").isEmpty || !(install.wuBundleId ?? "").isEmpty
        if !hasPackageIDs, let modified = meta.lastModified, modified > install.installedAt {
            return true
        }
        return false
    }

    private static func differs(_ local: String?, _ remote: String?) -> Bool {
        let a = (local ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let b = (remote ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a.caseInsensitiveCompare(b) != .orderedSame
    }

    /// Checks installed games against the Store and returns `[productId: GameUpdate]`
    /// for games with a newer Store package. Games with an active download are skipped.
    static func checkUpdates(
        installs: [InstalledGame],
        activeTaskIDs: Set<String>,
        fetchMetadata: @escaping @Sendable ([String]) async -> [String: StorePackageMetadata] = { _ in [:] },
        resolve: @escaping @Sendable (String) async throws -> InstallPlan
    ) async -> [String: GameUpdate] {
        let candidates = installs.filter { !activeTaskIDs.contains($0.productId) }
        guard !candidates.isEmpty else { return [:] }

        let ids = candidates.map(\.productId)
        let metadataByProduct = await fetchMetadata(ids)

        var updates: [String: GameUpdate] = [:]
        await withTaskGroup(of: (String, GameUpdate?).self) { group in
            for install in candidates {
                let meta = metadataByProduct[install.productId.uppercased()]
                group.addTask {
                    guard let plan = try? await resolve(install.productId),
                          let choice = plan.gameChoice,
                          isUpdateAvailable(install: install, latestContentId: choice.contentId, storeMeta: meta) else {
                        return (install.productId, nil)
                    }
                    let update = GameUpdate(
                        choice: choice,
                        packageId: meta?.packageId,
                        wuBundleId: meta?.wuBundleId,
                        lastModified: meta?.lastModified
                    )
                    return (install.productId, update)
                }
            }
            for await (productId, update) in group {
                if let update {
                    updates[productId] = update
                }
            }
        }
        return updates
    }
}
