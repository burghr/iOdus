import Foundation

/// An add-on (DLC) that the account has access to.
struct AddOn: Equatable {
    let id: String
    let title: String
    let tileArt: URL?
}

/// Rules for add-ons with a package. An add-on that is only a license needs no
/// install: the runtime asks the Store for it (XStoreAcquireLicenseForDurablesAsync).
/// An add-on with a package goes to the DLC folder of its game. The runtime finds
/// it there (XPackageEnumeratePackages) and the backend mounts it.
enum AddOnRules {
    /// The add-ons with access, by the product ID of their game.
    static func byGame(access: [String: Access], products: [String: CatalogProduct]) -> [String: [AddOn]] {
        var result: [String: [AddOn]] = [:]
        for (id, _) in access {
            guard let product = products[id], product.kind == "Durable" else { continue }
            for parent in product.addOnParents {
                result[parent, default: []].append(AddOn(id: id, title: product.title, tileArt: product.tileArt))
            }
        }
        for key in result.keys {
            result[key]?.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return result
    }

    /// The DLC folder of a game: "DLC" in the game folder.
    static func folder(gamePath: String) -> URL {
        URL(fileURLWithPath: gamePath, isDirectory: true).appendingPathComponent("DLC", isDirectory: true)
    }

    /// The folder of one add-on in the DLC folder of its game.
    static func destination(gamePath: String, addOnId: String) -> URL {
        folder(gamePath: gamePath).appendingPathComponent(addOnId, isDirectory: true)
    }

    /// XODUS_CONTENT_ROOTS for the runtime: the DLC folder as a Windows path on
    /// drive Z:, or nil when the game has no DLC folder. The runtime takes a list
    /// with ";", so a path with ";" cannot be used.
    static func contentRoots(gamePath: String, fileManager: FileManager = .default) -> String? {
        let url = folder(gamePath: gamePath).standardizedFileURL
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue,
              url.path.hasPrefix("/"), !url.path.contains(";") else { return nil }
        return "Z:" + url.path.replacingOccurrences(of: "/", with: "\\")
    }
}
