// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import JellyfinAPI
import Testing
@testable import Arcfin

/// Recent searches, the library's sort and rating filters, and how titles read on cards.
@MainActor
struct RecentSearchesTests {
    private func adding(_ terms: [String]) -> [String] {
        RecentSearches.decode(terms.reduce(Data()) { RecentSearches.adding($1, to: $0) })
    }

    @Test("The newest search comes first")
    func newestFirst() {
        #expect(adding(["dune", "alien", "heat"]) == ["heat", "alien", "dune"])
    }

    @Test("Searching again moves it to the front once, whatever its case")
    func noDuplicates() {
        #expect(adding(["dune", "alien", "DUNE"]) == ["DUNE", "alien"])
    }

    @Test("Spaces are trimmed, and terms under two letters aren't kept")
    func trimsAndSkipsShort() {
        #expect(adding(["  dune \n", "a", " ", ""]) == ["dune"])
    }

    @Test("Only the last eight are kept")
    func keepsEight() {
        let terms = (1...12).map { "term \($0)" }
        #expect(adding(terms) == (5...12).reversed().map { "term \($0)" })
    }

    @Test("A broken stored list reads as empty")
    func brokenData() {
        #expect(RecentSearches.decode(Data("not json".utf8)).isEmpty)
        #expect(RecentSearches.decode(Data()).isEmpty)
    }
}

@MainActor
struct LibraryFilterTests {
    @Test("Ratings go from least to most mature; unknown ones go last, by name")
    func ratingOrder() {
        let ordered = LibraryExtraFilters.ordered(["R", "Unrated", "TV-Y", "PG-13", "G", "AO", "TV-MA"])
        #expect(ordered == ["G", "TV-Y", "PG-13", "R", "TV-MA", "AO", "Unrated"])
    }

    @Test("The slider at a rating keeps it and everything milder; at the end, there's no limit")
    func ratingSlider() {
        let ordered = ["G", "PG", "PG-13", "R"]
        #expect(LibraryExtraFilters.ratings(upToStep: 1, in: ordered) == ["G", "PG"])
        #expect(LibraryExtraFilters.ratings(upToStep: 0, in: ordered) == ["G"])
        #expect(LibraryExtraFilters.ratings(upToStep: 4, in: ordered).isEmpty)
        for step in 0...ordered.count {
            let picked = LibraryExtraFilters.ratings(upToStep: step, in: ordered)
            #expect(LibraryExtraFilters.ratingStep(picked, in: ordered) == step)
        }
    }

    @Test("Each filter on its own counts as active; matching all genres doesn't")
    func isActive() {
        #expect(!LibraryExtraFilters().isActive)
        #expect(!LibraryExtraFilters(matchAllGenres: true).isActive)
        let filters = [
            LibraryExtraFilters(officialRatings: ["PG"]), LibraryExtraFilters(minRating: 7),
            LibraryExtraFilters(tags: ["4K"]), LibraryExtraFilters(quality: .uhd), LibraryExtraFilters(hasSubtitles: true),
        ]
        for filter in filters {
            #expect(filter.isActive)
        }
    }

    private static let jellyfinSortFields: Set<String> = ["SortName", "DateCreated", "PremiereDate", "CommunityRating", "Genres"]

    @Test("Every sort sends a field and order Jellyfin knows", arguments: LibrarySortOption.allCases)
    func sortMapsToJellyfin(_ option: LibrarySortOption) {
        #expect(Self.jellyfinSortFields.contains(option.sortBy))
        #expect(["Ascending", "Descending"].contains(option.sortOrder))
    }

    @Test("Newest, highest and most recent sort descending; names A–Z and oldest ascending")
    func sortDirections() {
        #expect(LibrarySortOption.nameAsc.sortOrder == "Ascending")
        #expect(LibrarySortOption.nameDesc.sortOrder == "Descending")
        #expect(LibrarySortOption.dateAddedDesc.sortOrder == "Descending")
        #expect(LibrarySortOption.releaseDateDesc.sortOrder == "Descending")
        #expect(LibrarySortOption.releaseDateAsc.sortOrder == "Ascending")
        #expect(LibrarySortOption.ratingDesc.sortOrder == "Descending")
    }

    @Test("Playlist order is offered only for playlists")
    func playlistOrder() {
        #expect(!LibrarySortOption.standard.contains(.playlistOrder))
        #expect(Set(LibrarySortOption.standard).union([.playlistOrder]) == Set(LibrarySortOption.allCases))
    }

    /// Every choice in the library's sort and filter menus, so a new one fails until it's translated.
    @Test(arguments: ["de", "es", "fr", "it", "ja", "ko", "nl", "pt-BR", "ru", "zh-Hans"])
    func menusAreTranslated(language: String) throws {
        let texts = LibrarySortOption.allCases.map(\.rawValue) + LibraryWatchedFilter.allCases.map(\.rawValue)
            + LibraryQualityFilter.allCases.map(\.rawValue).filter { $0 != "HD" && $0 != "4K" }
        let app = Bundle(for: AuthManager.self)
        let strings = try #require(app.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)))
        let untranslated = texts.filter { strings.localizedString(forKey: $0, value: "\u{0}", table: nil) == "\u{0}" }
        #expect(untranslated.isEmpty, "\(untranslated.sorted())")
    }
}

@MainActor
struct TitleTextTests {
    private func episode(_ name: String = "Pilot", series: String? = "The Show", season: Int? = 1, number: Int? = 4) -> MediaItem {
        MediaItem(id: "e", name: name, type: .episode, seriesName: series, indexNumber: number, parentIndexNumber: season)
    }

    private let movie = MediaItem(id: "m", name: "The Film", type: .movie, productionYear: 2024)

    @Test("Home names an episode by its show, with its code and name underneath")
    func homeEpisode() {
        #expect(HomeText.title(episode()) == "The Show")
        #expect(HomeText.subtitle(episode()) == "S1E4 · Pilot")
        #expect(HomeText.episodeLabel(episode()) == "S1E4")
        #expect(HomeText.heroMeta(episode()) == "S1E4 · Pilot")
    }

    @Test("Home falls back to what an episode has")
    func homeEpisodeFallbacks() {
        #expect(HomeText.title(episode(series: nil)) == "Pilot")
        #expect(HomeText.title(episode(series: "")) == "Pilot")
        #expect(HomeText.subtitle(episode("", season: nil)) == "E4")
        #expect(HomeText.subtitle(episode("", season: nil, number: nil)) == nil)
        #expect(HomeText.episodeLabel(episode(season: nil, number: nil)) == nil)
    }

    @Test("Home shows a film's year, and no episode label")
    func homeMovie() {
        #expect(HomeText.title(movie) == "The Film")
        #expect(HomeText.subtitle(movie) == "2024")
        #expect(HomeText.episodeLabel(movie) == nil)
        #expect(HomeText.heroMeta(movie).hasPrefix("2024 · "))
    }

    @Test("Library cards name an episode by its show, too")
    func libraryCards() {
        #expect(LibraryItemText.title(episode()) == "The Show")
        #expect(LibraryItemText.subtitle(episode()) == "S1 · E4 · Pilot")
        #expect(LibraryItemText.title(episode(series: nil)) == "Pilot")
        #expect(LibraryItemText.subtitle(episode(series: nil)) == "S1 · E4")
        #expect(LibraryItemText.subtitle(movie) == "2024")
    }

    @Test("A run of episodes says how many, and which seasons")
    func showGroups() {
        let several = [episode(season: 1), episode(season: 3), episode(season: 2)]
        #expect(LibraryItemText.showGroupSubtitle(several).hasSuffix(" · S1–S3"))
        #expect(LibraryItemText.showGroupSubtitle([episode(season: 2), episode(season: 2)]).contains(" · "))
        #expect(!LibraryItemText.showGroupSubtitle([episode(season: nil)]).contains(" · "))
    }

    @Test("Search shows an episode's code only when it has both numbers")
    func searchCode() {
        #expect(SearchText.episodeCode(episode()) == "S1E4")
        #expect(SearchText.episodeCode(episode(season: nil)) == nil)
        #expect(SearchText.episodeCode(movie) == nil)
    }
}

struct SeerrCancellationTests {
    @Test("A cancelled load isn't shown as an error")
    func cancellation() {
        #expect(SeerrRepository.isCancellation(CancellationError()))
        #expect(SeerrRepository.isCancellation(URLError(.cancelled)))
        #expect(!SeerrRepository.isCancellation(URLError(.timedOut)))
        #expect(!SeerrRepository.isCancellation(NSError(domain: "test", code: 1)))
    }
}
