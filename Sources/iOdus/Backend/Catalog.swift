import Foundation

struct CatalogProduct {
    let id: String
    let kind: String
    let title: String
    let publisher: String?
    let tileArt: URL?   // Square box art
    let heroArt: URL?   // Wide art for the background
    var titleId: String? = nil  // Xbox title ID, to match the title history
    /// The products in this product when all its SKUs are bundles (for example
    /// "Avowed Standard Edition" holds "Avowed"). Empty for a normal game.
    var bundledIds: Set<String> = []
    /// True when the packages are for Xbox consoles only, with no Windows PC package.
    var consoleOnly = false
    /// The launcher of the publisher when the Store has no package for the game, or only a
    /// starter (for example "the EA app"). Xodus cannot install these games.
    var launcher: String? = nil
    /// True when the Store has no package that iOdus can install.
    var noPackage = false
    /// The games that this add-on (DLC) is for: the "addOnParent" products. Empty for a game.
    var addOnParents: Set<String> = []
}

/// The text, pictures, and facts of a Store page.
struct StoreDetails: Equatable {
    var description = ""
    var screenshots: [URL] = []
    var trailer: URL?           // HLS stream
    var trailerPreview: URL?
    var genres: [String] = []
    var released: Date?
    var ageRating: String?      // "PEGI 7"
    var rating: Double?         // Average stars of all time
    var ratingCount = 0
    var developer: String?
    var features: [String] = []

    /// The game is not out yet: Game Pass lists some games months before their release.
    var upcoming: Bool { (released ?? .distantPast) > Date() }

    /// "24 February 2027". A release at midnight UTC is a date without a time:
    /// show that day in every time zone, not the day before in the Americas.
    var releaseText: String? {
        guard let released else { return nil }
        var style = Date.FormatStyle(date: .long, time: .omitted)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        if utc.dateComponents([.hour, .minute, .second], from: released) == DateComponents(hour: 0, minute: 0, second: 0) {
            style.timeZone = utc.timeZone
        }
        return released.formatted(style)
    }

    /// The pictures of the media strip: the trailer first, then the screenshots.
    var media: [StoreMedia] {
        (trailer.map { [StoreMedia.trailer($0, preview: trailerPreview ?? screenshots.first)] } ?? [])
            + screenshots.map(StoreMedia.screenshot)
    }

    /// "Action · Adventure · 2025 · PEGI 7 · ★ 3.9 (3,333)"
    var facts: String {
        var parts = Array(genres.prefix(3))
        if let released { parts.append(String(Calendar.current.component(.year, from: released))) }
        if let ageRating { parts.append(ageRating) }
        if let rating {
            parts.append("\u{2605} \(String(format: "%.1f", rating)) (\(ratingCount.grouped))")
        }
        return parts.joined(separator: " · ")
    }
}

enum StoreMedia: Equatable {
    case trailer(URL, preview: URL?)
    case screenshot(URL)

    var picture: URL? {
        switch self {
        case .trailer(_, let preview): preview
        case .screenshot(let url): url
        }
    }
}

/// Reads public product data from the Microsoft Store display catalog.
/// No sign-in is necessary.
struct Catalog {
    static let tilePurposes = ["BoxArt", "FeaturePromotionalSquareArt", "Poster", "TitledPoster"]
    static let heroPurposes = ["SuperHeroArt", "TitledHeroArt", "Hero", "Screenshot"]

    let session: URLSession

    func products(ids: [String], market: String) async throws -> [String: CatalogProduct] {
        var result: [String: CatalogProduct] = [:]
        let unique = Array(Set(ids)).sorted()
        let batches = stride(from: 0, to: unique.count, by: 25).map { Array(unique[$0..<min($0 + 25, unique.count)]) }
        try await withThrowingTaskGroup(of: [CatalogProduct].self) { group in
            for batch in batches {
                group.addTask { try await fetch(batch, market: market) }
            }
            for try await products in group {
                for product in products { result[product.id] = product }
            }
        }
        return result
    }

    private func fetch(_ ids: [String], market: String) async throws -> [CatalogProduct] {
        var components = URLComponents(string: "https://displaycatalog.mp.microsoft.com/v7.0/products")!
        components.queryItems = [
            URLQueryItem(name: "bigIds", value: ids.joined(separator: ",")),
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "languages", value: "en-us,neutral"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BackendError.failed("The Store catalog request failed.")
        }
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let products = root["Products"] as? [[String: Any]] else {
            throw BackendError.invalidResponse("The Store catalog gave an unknown response.")
        }
        return products.compactMap(Self.parse)
    }

    static func parse(_ product: [String: Any]) -> CatalogProduct? {
        guard let id = (product["ProductId"] as? String)?.uppercased() else { return nil }
        let localized = (product["LocalizedProperties"] as? [[String: Any]])?.first
        let images = localized?["Images"] as? [[String: Any]] ?? []
        return CatalogProduct(
            id: id,
            kind: product["ProductKind"] as? String ?? "",
            title: localized?["ProductTitle"] as? String ?? id,
            publisher: localized?["PublisherName"] as? String,
            tileArt: image(images, tilePurposes, squareOnly: true) ?? image(images, tilePurposes, squareOnly: false),
            heroArt: image(images, heroPurposes, squareOnly: false),
            titleId: titleId(product),
            bundledIds: bundledIds(product),
            consoleOnly: consoleOnly(product),
            launcher: launcher(product),
            noPackage: noPackage(product),
            addOnParents: addOnParents(product))
    }

    /// The parent games of an add-on, from the related products of each market.
    static func addOnParents(_ product: [String: Any]) -> Set<String> {
        var ids = Set<String>()
        for market in product["MarketProperties"] as? [[String: Any]] ?? [] {
            for related in market["RelatedProducts"] as? [[String: Any]] ?? []
            where (related["RelationshipType"] as? String)?.caseInsensitiveCompare("addOnParent") == .orderedSame {
                if let id = (related["RelatedProductId"] as? String)?.uppercased() { ids.insert(id) }
            }
        }
        return ids
    }

    /// The launcher that installs a game with no Store package, or with only a starter for
    /// the launcher. Nil for a game with a real package, for a bundle, and for a product
    /// with no SKU data.
    static func launcher(_ product: [String: Any]) -> String? {
        let skus = (product["DisplaySkuAvailabilities"] as? [[String: Any]] ?? [])
            .compactMap { ($0["Sku"] as? [String: Any])?["Properties"] as? [String: Any] }
        guard !skus.isEmpty, !skus.allSatisfy({ $0["IsBundle"] as? Bool == true }) else { return nil }
        let family = (product["Properties"] as? [String: Any])?["PackageFamilyName"] as? String ?? ""
        let known = launchers[family.split(separator: ".").first.map(String.init) ?? ""]
        if skus.allSatisfy({ ($0["Packages"] as? [Any] ?? []).isEmpty }) { return known ?? "the launcher of the publisher" }
        let sizes = skus.flatMap(pcPackages).map { ($0["MaxDownloadSizeInBytes"] as? NSNumber)?.int64Value ?? .max }
        return sizes.max().map { $0 < maxStarterBytes } == true ? known : nil
    }

    /// The starter packages (GameStub) have 10.6 MB. Only a publisher with a known launcher
    /// counts, because a small game can have this size too.
    static let maxStarterBytes: Int64 = 20_000_000

    /// The packages that iOdus can install: MSIXVC for the Windows desktop.
    private static func pcPackages(_ sku: [String: Any]) -> [[String: Any]] {
        (sku["Packages"] as? [[String: Any]] ?? []).filter { package in
            package["PackageFormat"] as? String == "MSIXVC"
                && (package["PlatformDependencies"] as? [[String: Any]] ?? [])
                    .contains { $0["PlatformName"] as? String == "Windows.Desktop" }
        }
    }

    static let launchers = [
        "ElectronicArtsMobile": "the EA app",
        "Ubisoft": "Ubisoft Connect",
        "BlizzardEntertainmentInc": "Battle.net",
        "RiotGames": "the Riot Client",
    ]

    /// The bundled product IDs, when all SKUs of the product are bundles.
    static func bundledIds(_ product: [String: Any]) -> Set<String> {
        let skus = (product["DisplaySkuAvailabilities"] as? [[String: Any]] ?? [])
            .compactMap { ($0["Sku"] as? [String: Any])?["Properties"] as? [String: Any] }
        guard !skus.isEmpty, skus.allSatisfy({ $0["IsBundle"] as? Bool == true }) else { return [] }
        var ids = Set<String>()
        for sku in skus {
            for item in sku["BundledSkus"] as? [[String: Any]] ?? [] {
                if let id = (item["BigId"] as? String)?.uppercased() { ids.insert(id) }
            }
        }
        return ids
    }

    /// True when the packages name the Xbox platform and not the Windows desktop.
    static func consoleOnly(_ product: [String: Any]) -> Bool {
        var platforms = Set<String>()
        for availability in product["DisplaySkuAvailabilities"] as? [[String: Any]] ?? [] {
            let properties = (availability["Sku"] as? [String: Any])?["Properties"] as? [String: Any]
            for package in properties?["Packages"] as? [[String: Any]] ?? [] {
                for dependency in package["PlatformDependencies"] as? [[String: Any]] ?? [] {
                    if let name = dependency["PlatformName"] as? String { platforms.insert(name) }
                }
            }
        }
        return platforms.contains("Windows.Xbox") && !platforms.contains("Windows.Desktop")
    }

    /// True when the Store has no package that iOdus can install: only MSIXVC packages for
    /// the Windows desktop work. The PC package of an original Xbox or Xbox 360 game is only
    /// a starter for Microsoft's emulator, and some publishers have only a starter for their
    /// launcher. False for a bundle, for a game that is not out
    /// yet, and for a product with no SKU data.
    static func noPackage(_ product: [String: Any]) -> Bool {
        let skus = (product["DisplaySkuAvailabilities"] as? [[String: Any]] ?? [])
            .compactMap { ($0["Sku"] as? [String: Any])?["Properties"] as? [String: Any] }
        guard !skus.isEmpty, !skus.allSatisfy({ $0["IsBundle"] as? Bool == true }),
              (releaseDate(product) ?? .distantPast) <= Date() else { return false }
        let family = (product["Properties"] as? [String: Any])?["PackageFamilyName"] as? String ?? ""
        return family.hasPrefix("Xbox360BackwardCompatibil.") || launcher(product) != nil || skus.flatMap(pcPackages).isEmpty
    }

    /// The release date of the first market. Nil when the Store has none. The Store also has
    /// dates such as 9998-12-30 for games that are out, so a date after ten years is no date.
    static func releaseDate(_ product: [String: Any]) -> Date? {
        let market = (product["MarketProperties"] as? [[String: Any]])?.first
        guard let raw = market?["OriginalReleaseDate"] as? String, raw.count >= 10 else { return nil }
        let formatter = ISO8601DateFormatter()
        var released = raw.count >= 19 ? formatter.date(from: raw.prefix(19) + "Z") : nil
        if released == nil {
            formatter.formatOptions = [.withFullDate]
            released = formatter.date(from: String(raw.prefix(10)))
        }
        return released.flatMap { $0.timeIntervalSinceNow > 10 * 365 * 86400 ? nil : $0 }
    }

    /// The Xbox title ID from `AlternateIds`, as a decimal string.
    static func titleId(_ product: [String: Any]) -> String? {
        let ids = product["AlternateIds"] as? [[String: Any]] ?? []
        guard let raw = ids.first(where: { $0["IdType"] as? String == "XboxTitleId" })?["Value"] as? String,
              let number = UInt32(raw), number > 0 else { return nil }
        return String(number)
    }

    private static func image(_ images: [[String: Any]], _ purposes: [String], squareOnly: Bool) -> URL? {
        for purpose in purposes {
            for image in images where image["ImagePurpose"] as? String == purpose {
                if squareOnly {
                    let w = image["Width"] as? Int ?? 0, h = image["Height"] as? Int ?? 0
                    guard w > 0, w == h else { continue }
                }
                if let url = storeURL(image["Uri"], hostSuffix: "s-microsoft.com") { return url }
            }
        }
        return nil
    }

    /// An https URL on a Microsoft host. The catalog writes some as "//host/path".
    private static func storeURL(_ value: Any?, hostSuffix: String...) -> URL? {
        guard var uri = value as? String else { return nil }
        if uri.hasPrefix("//") { uri = "https:" + uri }
        guard let url = URL(string: uri), url.scheme == "https", let host = url.host,
              hostSuffix.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        return url
    }

    // MARK: - Store page details

    /// The details of one product for its Store page.
    func details(id: String, market: String) async throws -> StoreDetails? {
        var components = URLComponents(string: "https://displaycatalog.mp.microsoft.com/v7.0/products")!
        components.queryItems = [
            URLQueryItem(name: "bigIds", value: id),
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "languages", value: "en-us,neutral"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw BackendError.failed("The Store catalog request failed.")
        }
        return try Self.details(from: data)
    }

    static func details(from data: Data) throws -> StoreDetails? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let product = (root["Products"] as? [[String: Any]])?.first else { return nil }
        let localized = (product["LocalizedProperties"] as? [[String: Any]])?.first ?? [:]
        let market = (product["MarketProperties"] as? [[String: Any]])?.first ?? [:]
        let properties = product["Properties"] as? [String: Any] ?? [:]
        let images = localized["Images"] as? [[String: Any]] ?? []

        var details = StoreDetails()
        let text = (localized["ProductDescription"] as? String) ?? ""
        details.description = (text.isEmpty ? localized["ShortDescription"] as? String ?? "" : text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Each screenshot is listed once per device (Desktop/1, Xbox/1, Mobile/1...): keep the Desktop ones.
        let shots = images.filter { $0["ImagePurpose"] as? String == "Screenshot" }
        let desktop = shots.filter { ($0["ImagePositionInfo"] as? String)?.hasPrefix("Desktop/") == true }
        var seen = Set<URL>()
        details.screenshots = (desktop.isEmpty ? shots : desktop)
            .compactMap { storeURL($0["Uri"], hostSuffix: "s-microsoft.com") }
            .filter { seen.insert($0).inserted }
        let videos = (localized["CMSVideos"] as? [[String: Any]] ?? [])
            .sorted { ($0["VideoPurpose"] as? String == "HeroTrailer") && ($1["VideoPurpose"] as? String != "HeroTrailer") }
        if let video = videos.first(where: { storeURL($0["HLS"], hostSuffix: "microsoft.com", "xboxservices.com") != nil }) {
            details.trailer = storeURL(video["HLS"], hostSuffix: "microsoft.com", "xboxservices.com").map(trailerURL)
            details.trailerPreview = storeURL((video["PreviewImage"] as? [String: Any])?["Uri"], hostSuffix: "s-microsoft.com")
        }
        details.genres = properties["Categories"] as? [String]
            ?? (properties["Category"] as? String).map { [$0] } ?? []
        // "2027-02-23T16:00:00.0000000Z": the time counts, it is the next day in some time zones.
        details.released = releaseDate(product)
        details.ageRating = ageRating(market["ContentRatings"] as? [[String: Any]] ?? [])
        let allTime = (market["UsageData"] as? [[String: Any]] ?? []).first { $0["AggregateTimeSpan"] as? String == "AllTime" }
        if let count = allTime?["RatingCount"] as? Int, count > 0 {
            details.rating = (allTime?["AverageRating"] as? NSNumber)?.doubleValue
            details.ratingCount = count
        }
        details.developer = (localized["DeveloperName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let attributes = Set((properties["Attributes"] as? [[String: Any]] ?? []).compactMap { $0["Name"] as? String })
        details.features = featureNames.compactMap { attributes.contains($0.key) ? $0.label : nil }
        return details
    }

    /// The catalog gives trailers on cdn-dynmedia-1.microsoft.com, which refuses
    /// requests that do not come from Microsoft's sites ("Client IP address
    /// forbidden"). xbox.com plays the same files through its trailer CDN.
    static func trailerURL(_ url: URL) -> URL {
        guard url.host == "cdn-dynmedia-1.microsoft.com",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.host = "cdn.trailers.xboxservices.com"
        components.path = "/trailers/00000000-0000-0000-0000-000000000000" + components.path
        return components.url ?? url
    }

    /// "PEGI:7" -> "PEGI 7". PEGI first, then ESRB, then the first rating.
    /// ponytail: no per-market rating board (for example OFLC in New Zealand); add a market map if players ask.
    static func ageRating(_ ratings: [[String: Any]]) -> String? {
        let ids = ratings.compactMap { $0["RatingId"] as? String }
        guard let id = ids.first(where: { $0.hasPrefix("PEGI:") }) ?? ids.first(where: { $0.hasPrefix("ESRB:") }) ?? ids.first
        else { return nil }
        return id.replacingOccurrences(of: ":", with: " ")
    }

    /// The catalog attributes that the Store page shows, in this order.
    static let featureNames: [(key: String, label: String)] = [
        ("SinglePlayer", "Single player"),
        ("XblOnlineMultiPlayer", "Online multiplayer"),
        ("XblOnlineCoop", "Online co-op"),
        ("XblLocalMultiPlayer", "Local multiplayer"),
        ("XblLocalCoop", "Local co-op"),
        ("XblCrossPlatformMultiPlayer", "Cross-platform multiplayer"),
        ("XPA", "Xbox Play Anywhere"),
        ("XblCloudSaves", "Cloud saves"),
        ("XblAchievements", "Achievements"),
        ("Capability4k", "4K"),
        ("CapabilityHDR", "HDR"),
    ]
}
