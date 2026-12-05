import XCTest
@testable import iOdus

final class SocialStoreTests: XCTestCase {
    func testFriendsSortOnlineThenFavoritesThenName() {
        func f(_ tag: String, _ online: Bool, _ favorite: Bool) -> Friend {
            Friend(xuid: tag, gamertag: tag, online: online, presence: "", avatarUrl: nil, favorite: favorite, inParty: false)
        }
        let sorted = Friend.sorted([f("zed", false, false), f("amy", false, true), f("bob", true, false),
                                    f("cat", false, false), f("dan", true, true)])
        XCTAssertEqual(sorted.map(\.gamertag), ["dan", "bob", "amy", "cat", "zed"])
    }

    @MainActor
    func testFriendAvatarAllowsOnlyHttps() {
        let good = Friend(xuid: "1", gamertag: "a", online: false, presence: "",
                          avatarUrl: "https://images-eds-ssl.xboxlive.com/image?url=abc", favorite: false, inParty: false)
        let bad = Friend(xuid: "2", gamertag: "b", online: false, presence: "",
                         avatarUrl: "http://example.com/x.png", favorite: false, inParty: false)
        XCTAssertNotNil(good.avatar)
        XCTAssertNil(bad.avatar)
        // The Store image sizing must not change an Xbox picture URL.
        XCTAssertEqual(ImageStore.sized(good.avatar!, width: 200), good.avatar)
    }

    func testStoreProductsParseUpperCaseAndDeduplicate() throws {
        let json = #"{"productsList":[{"productId":"9nkx70bbcdrn","displayPrice":"Included"},{"productId":"9NKX70BBCDRN"},{"productId":"bad"},{"productId":"9pnsz7gmwcqz","displayPrice":"$19.99"},{"productId":"9N4XW3N02MNJ","displayPrice":""}]}"#
        let products = try StoreCatalog.products(from: Data(json.utf8))
        XCTAssertEqual(products.map(\.id), ["9NKX70BBCDRN", "9PNSZ7GMWCQZ", "9N4XW3N02MNJ"])
        XCTAssertEqual(products.map(\.price), ["Included", "$19.99", nil])
    }

    func testGamePassListSkipsTheHeaderAndAllowsAnEmptyList() throws {
        let full = #"[{"siglId":"x","title":"All PC Games"},{"id":"9nkx70bbcdrn"},{"id":"9NKX70BBCDRN"},{"id":"bad"},{"id":"9PNSZ7GMWCQZ"}]"#
        XCTAssertEqual(try StoreCatalog.gamePassIDs(from: Data(full.utf8)), ["9NKX70BBCDRN", "9PNSZ7GMWCQZ"])
        // "Leaving soon" between departures: only the header.
        let empty = #"[{"siglId":"x","title":"Leaving soon"}]"#
        XCTAssertEqual(try StoreCatalog.gamePassIDs(from: Data(empty.utf8)), [])
        XCTAssertThrowsError(try StoreCatalog.gamePassIDs(from: Data(#"[{"id":"9NKX70BBCDRN"}]"#.utf8)))
    }

    func testBrowseFiltersAndSorts() {
        let items = ["Starfield", "Forza Horizon™ 5", "DOOM Eternal", "Forza Motorsport"]
            .enumerated().map { StoreItem(id: "9N00000000\($0.offset)", title: $0.element) }
        XCTAssertEqual(StoreCatalog.browse(items, query: "", alphabetical: false).map(\.title), items.map(\.title))
        XCTAssertEqual(StoreCatalog.browse(items, query: "forza horizon 5", alphabetical: false).map(\.title),
                       ["Forza Horizon™ 5"])
        XCTAssertEqual(StoreCatalog.browse(items, query: " FORZA ", alphabetical: true).map(\.title),
                       ["Forza Horizon™ 5", "Forza Motorsport"])
        XCTAssertEqual(StoreCatalog.browse(items, query: "", alphabetical: true).first?.title, "DOOM Eternal")
    }

    @MainActor
    func testGamePageMediaStripTakesTheFocusBelowTheButtons() {
        let model = AppModel()
        model.startDemo()
        let id = model.games[0].id
        model.openDetail(id)
        model.storeDetails[id] = MockLibrary.storeDetails
        model.move(.down)
        XCTAssertEqual(model.detailMediaIndex, 0)
        model.move(.right)
        model.confirm()
        XCTAssertEqual(model.storeMedia, 1, "A on a screenshot opens the viewer.")
        model.move(.right)
        XCTAssertEqual(model.storeMedia, 2)
        model.back()
        XCTAssertNil(model.storeMedia)
        XCTAssertEqual(model.stack.last, .detail(id), "B closes the viewer, not the page.")
        model.move(.up)
        XCTAssertNil(model.detailMediaIndex)
    }

    @MainActor
    func testAGameThatIsNotOutYetHasNoInstallButton() throws {
        let model = AppModel()
        model.startDemo()
        let game = try XCTUnwrap(model.games.first { $0.installState == .notInstalled && $0.launcher == nil })
        XCTAssertEqual(model.detailActions(for: game).first, .primary)
        var details = MockLibrary.storeDetails
        details.released = Date().addingTimeInterval(60 * 60 * 24 * 80)
        model.storeDetails[game.id] = details
        XCTAssertFalse(model.detailActions(for: game).contains(.primary), "No Install before the release date.")
        details.released = Date().addingTimeInterval(-60)
        model.storeDetails[game.id] = details
        XCTAssertEqual(model.detailActions(for: game).first, .primary)
    }

    func testTrailersPlayFromTheXboxTrailerCDN() throws {
        let raw = try XCTUnwrap(URL(string: "https://cdn-dynmedia-1.microsoft.com/is/content/microsoftassets/ef7b-AVS.m3u8?packagedStreaming=true"))
        XCTAssertEqual(Catalog.trailerURL(raw).absoluteString,
                       "https://cdn.trailers.xboxservices.com/trailers/00000000-0000-0000-0000-000000000000/is/content/microsoftassets/ef7b-AVS.m3u8?packagedStreaming=true")
        let other = try XCTUnwrap(URL(string: "https://example.xboxservices.com/a.m3u8"))
        XCTAssertEqual(Catalog.trailerURL(other), other)
    }

    func testAReleaseAtMidnightUTCKeepsItsDay() throws {
        var details = StoreDetails()
        details.released = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-02-23T00:00:00Z"))
        XCTAssertTrue(try XCTUnwrap(details.releaseText).contains("23"))
    }

    @MainActor
    func testSeeAllTileOpensTheWholeList() {
        let model = AppModel()
        let items = (0..<3).map { StoreItem(id: "9N000000000\($0)", title: "Game \($0)", gamePass: true) }
        model.storeRows = [StoreRow(id: "all", title: "All", items: items, all: items.map(\.id) + ["9N0000000009"])]
        model.storeIndex = [0]
        model.storeFocus = .rows
        for _ in 0..<5 { model.moveStore(.right) }
        XCTAssertEqual(model.storeIndex[0], 3, "Right stops on the See all tile after the last game.")
        model.confirmStore()
        XCTAssertEqual(model.storeBrowse?.id, "all")
        XCTAssertEqual(model.storeFocus, .results)
        XCTAssertEqual(model.storeResults.map(\.id), items.map(\.id), "The row's games show before the rest load.")
        model.setStoreSearch("game 2")
        XCTAssertEqual(model.storeResults.map(\.title), ["Game 2"])
        model.closeStoreBrowse()
        XCTAssertNil(model.storeBrowse)
        XCTAssertFalse(model.showsStoreResults)
    }

    func testStoreDetailsParseTheCatalogShape() throws {
        let json = ##"""
        {"Products":[{"ProductId":"9NGLST31DG26",
         "LocalizedProperties":[{"ProductTitle":"Digging","ProductDescription":"  Dig a hole.\n ","ShortDescription":"Short",
           "DeveloperName":"DoubleBee","PublisherName":"rokaplay",
           "Images":[{"ImagePurpose":"Screenshot","Uri":"//store-images.s-microsoft.com/image/a"},
                     {"ImagePurpose":"BoxArt","Uri":"//store-images.s-microsoft.com/image/box"},
                     {"ImagePurpose":"Screenshot","Uri":"https://evil.example/b"},
                     {"ImagePurpose":"Screenshot","Uri":"//store-images.s-microsoft.com/image/c"}],
           "CMSVideos":[{"VideoPurpose":"Gameplay","HLS":"https://cdn-dynmedia-1.microsoft.com/is/content/x/other.m3u8"},
                        {"VideoPurpose":"HeroTrailer","HLS":"https://cdn-dynmedia-1.microsoft.com/is/content/x/hero.m3u8",
                         "PreviewImage":{"Uri":"//store-images.s-microsoft.com/image/preview"}}]}],
         "MarketProperties":[{"OriginalReleaseDate":"2025-12-09T14:00:00.0000000Z",
           "ContentRatings":[{"RatingSystem":"ESRB","RatingId":"ESRB:E"},{"RatingSystem":"PEGI","RatingId":"PEGI:7"}],
           "UsageData":[{"AggregateTimeSpan":"7Days","AverageRating":3.7,"RatingCount":12},
                        {"AggregateTimeSpan":"AllTime","AverageRating":3.9,"RatingCount":3333}]}],
         "Properties":{"Categories":["Simulation","Family & kids"],
           "Attributes":[{"Name":"XblCloudSaves"},{"Name":"SinglePlayer"},{"Name":"ConsoleGen9Optimized"}]}}]}
        """##
        let details = try XCTUnwrap(Catalog.details(from: Data(json.utf8)))
        XCTAssertEqual(details.description, "Dig a hole.")
        XCTAssertEqual(details.screenshots.map(\.absoluteString),
                       ["https://store-images.s-microsoft.com/image/a", "https://store-images.s-microsoft.com/image/c"],
                       "Only Store screenshots on the Store image host.")
        XCTAssertEqual(details.trailer?.lastPathComponent, "hero.m3u8", "The hero trailer comes first.")
        XCTAssertEqual(details.trailerPreview?.lastPathComponent, "preview")
        XCTAssertEqual(details.genres, ["Simulation", "Family & kids"])
        XCTAssertEqual(details.released.map { Calendar(identifier: .gregorian).component(.year, from: $0) }, 2025)
        XCTAssertEqual(details.ageRating, "PEGI 7")
        XCTAssertEqual(details.rating, 3.9)
        XCTAssertEqual(details.ratingCount, 3333)
        XCTAssertEqual(details.developer, "DoubleBee")
        XCTAssertEqual(details.features, ["Single player", "Cloud saves"], "In the order of featureNames; unknown names drop.")
        XCTAssertEqual(details.media.count, 3)
        XCTAssertNil(try Catalog.details(from: Data(#"{"Products":[]}"#.utf8)))
    }

    func testStoreDetailsKeepOneScreenshotPerPositionAndXboxTrailers() throws {
        let json = ##"""
        {"Products":[{"LocalizedProperties":[{
           "Images":[{"ImagePurpose":"Screenshot","ImagePositionInfo":"Desktop/1","Uri":"//store-images.s-microsoft.com/image/a"},
                     {"ImagePurpose":"Screenshot","ImagePositionInfo":"Xbox/1","Uri":"//store-images.s-microsoft.com/image/a"},
                     {"ImagePurpose":"Screenshot","ImagePositionInfo":"Mobile/1","Uri":"//store-images.s-microsoft.com/image/a-small"},
                     {"ImagePurpose":"Screenshot","ImagePositionInfo":"Desktop/2","Uri":"//store-images.s-microsoft.com/image/b"}],
           "CMSVideos":[{"VideoPurpose":"HeroTrailer","HLS":"https://cdn.trailers.xboxservices.com/t/manifest.m3u8"},
                        {"VideoPurpose":"Gameplay","HLS":"https://evilxboxservices.com/t/manifest.m3u8"}]}]}]}
        """##
        let details = try XCTUnwrap(Catalog.details(from: Data(json.utf8)))
        XCTAssertEqual(details.screenshots.map(\.lastPathComponent), ["a", "b"], "One per position, the Desktop one.")
        XCTAssertEqual(details.trailer?.host, "cdn.trailers.xboxservices.com")
    }

    @MainActor
    func testStorePageMovesBetweenTheButtonTheStripAndTheViewer() {
        let model = AppModel()
        model.account = .ready
        let item = StoreItem(id: "9NGLST31DG26", title: "Digging")
        model.storeItems[item.id] = item
        model.stack = [.home, .store, .storeItem(item.id)]
        model.storeDetails[item.id] = StoreDetails(
            screenshots: [URL(string: "https://store-images.s-microsoft.com/image/a")!,
                          URL(string: "https://store-images.s-microsoft.com/image/b")!],
            trailer: URL(string: "https://cdn-dynmedia-1.microsoft.com/is/content/x/hero.m3u8"))
        model.moveStoreItem(.right)
        XCTAssertEqual(model.storeItemIndex, 0, "Right on the button does nothing.")
        model.moveStoreItem(.down)
        XCTAssertEqual(model.storeItemIndex, 1, "Down goes to the trailer.")
        for _ in 0..<5 { model.moveStoreItem(.right) }
        XCTAssertEqual(model.storeItemIndex, 3, "Right stops on the last screenshot.")
        model.confirmStoreItem(item.id)
        XCTAssertEqual(model.storeMedia, 2)
        model.moveStoreItem(.left)
        XCTAssertEqual(model.storeMedia, 1, "Left and right page through the viewer.")
        model.back()
        XCTAssertNil(model.storeMedia, "B closes the viewer first.")
        XCTAssertEqual(model.stack.count, 3, "and stays on the Store page.")
        model.moveStoreItem(.up)
        XCTAssertEqual(model.storeItemIndex, 0)
    }

    func testPlayerProfileDecodesTheBackendShape() throws {
        let json = ##"{"xuid":"2533274800000001","gamertag":"Player One","gamerscore":"48215","online":true,"presence":"YouTube","counts":{"friends":10,"followers":14,"following":1},"tenure":"11","colors":{"primary":"#54A81B"},"isSelf":true}"##
        let profile = try JSONDecoder().decode(PlayerProfile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.gamerscoreValue, 48_215)
        XCTAssertEqual(profile.counts?.friends, 10)
        XCTAssertEqual(48_215.grouped, "48,215")
    }

    /// Live Store requests. Run with IODUS_NETWORK_TESTS=1.
    func testLiveStoreLists() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IODUS_NETWORK_TESTS"] == "1")
        let catalog = StoreCatalog(session: .shared, market: "US")
        let recent = try await catalog.recentGamePass()
        let trending = try await catalog.trending()
        let all = try await catalog.gamePassList(StoreCatalog.allPCGamePass)
        _ = try await catalog.gamePassList(StoreCatalog.comingToGamePass)
        _ = try await catalog.gamePassList(StoreCatalog.leavingGamePass)
        XCTAssertGreaterThan(all.count, recent.count)
        // A "See all" page loads every game of the list in one go.
        let allItems = try await catalog.items(all.map { ($0, nil as String?) }, gamePass: true)
        XCTAssertGreaterThan(allItems.count, all.count * 9 / 10)
        XCTAssertFalse(recent.isEmpty)
        XCTAssertFalse(trending.isEmpty)
        let details = try await Catalog(session: .shared).details(id: recent[0], market: "US")
        XCTAssertNotNil(details)
        XCTAssertFalse(details?.screenshots.isEmpty ?? true)
        let results = try await catalog.items(catalog.search("forza"))
        XCTAssertTrue(results.contains { $0.title.contains("Forza") })
    }
}

final class AchievementTests: XCTestCase {
    func testDecodesTheBackendShapeAndSorts() throws {
        let json = #"""
        [{"id":"a:1","name":"Locked","description":"d","gamerscore":10,"iconUrl":null,"state":"locked","progress":0.0,"secret":false,"revoked":false,"unlockedAt":null},
         {"id":"a:2","name":"Old","description":"d","gamerscore":20,"iconUrl":"https://images-eds-ssl.xboxlive.com/image?url=x","state":"unlocked","progress":null,"secret":true,"revoked":false,"unlockedAt":"2026-10-07T01:40:59.7600000Z"},
         {"id":"a:3","name":"Half","description":"d","gamerscore":30,"iconUrl":null,"state":"in-progress","progress":0.5,"secret":false,"revoked":false,"unlockedAt":null},
         {"id":"a:4","name":"New","description":"d","gamerscore":40,"iconUrl":null,"state":"unlocked","progress":1.0,"secret":false,"revoked":false,"unlockedAt":"2026-11-01T10:00:00Z"}]
        """#
        let items = try JSONDecoder().decode([Achievement].self, from: Data(json.utf8))
        let sorted = Achievement.sorted(items)
        XCTAssertEqual(sorted.map(\.name), ["New", "Old", "Half", "Locked"])
        let list = AchievementList(titleId: "1", partial: false, items: sorted)
        XCTAssertEqual(list.unlocked, 2)
        XCTAssertEqual(list.earnedScore, 60)
        XCTAssertEqual(list.totalScore, 100)
        XCTAssertNotNil(sorted[1].icon)
    }
}
