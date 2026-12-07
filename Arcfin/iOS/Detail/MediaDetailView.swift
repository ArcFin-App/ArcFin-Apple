// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI
import AVFoundation
import Combine
import CastKit
import JellyfinAPI
import AppIntents
import SeerrAPI
import SwiftData
import Persistence

struct MediaDetailView: View {
    let item: MediaItem
    /// Passed down from whichever screen pushed this view (Home/Library/PersonDetail each
    /// own their own @Namespace) so the Similar/Recommended rows below can zoom into a
    /// further MediaDetailView the same way the original poster tap did. nil when reached
    /// from a source that doesn't do the zoom transition (e.g. the Home hero banner).
    var zoomNamespace: Namespace.ID? = nil

    @Environment(MediaRepository.self) private var mediaRepo
    @Environment(SeerrRepository.self) private var seerrRepo
    @Environment(AuthManager.self) private var authManager
    @Environment(DownloadManager.self) private var downloadManager

    @State private var model: MediaDetailModel
    @State private var showSubtitleSearch = false
    @State private var openedCollection: MediaItem?
    @State private var openedPlaylist: MediaItem?
    @State private var selectedEpisode: MediaItem?
    @State private var selectedPerson: MediaPerson?
    @State private var youTubeTrailer: RemoteTrailer?
    @AppStorage("trailersEnabled") private var trailersEnabled = true
    @AppStorage("spoilerProtection") private var spoilerProtection = false
    @AppStorage("youtubeTrailersEnabled") private var youtubeTrailersEnabled = true
    @State private var requestingSeerrItem: SeerrItem?
    @State private var openedSeerrItem: SeerrItem?
    @State private var watchParty: WatchPartyLaunch?
    @State private var arcsTitle: ArcsTitle?
    @State private var routeBridge = RouteButtonBridge()

    private let headerMetrics = DetailHeaderMetrics(
        heroHeight: 440, titleStyle: .largeTitle,
        backdropFillWidth: 1600, posterFillWidth: 900
    )

    init(item: MediaItem, zoomNamespace: Namespace.ID? = nil) {
        self.item = item
        self.zoomNamespace = zoomNamespace
        _model = State(initialValue: MediaDetailModel(item: item))
    }

    var body: some View {
        let shareURL = model.shareURL(authManager: authManager)
        // Opened in landscape (or while the player still held the screen in landscape), the
        // page kept that width after turning to portrait and ran past both edges, even pinned
        // with containerRelativeFrame; the width read here follows the turn.
        GeometryReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    MediaDetailHero(item: item, detail: model.detail, awards: model.awards, metrics: headerMetrics,
                                    isNarrow: proxy.size.width < 600) { url in Task { await model.loadHeroTint(from: url) } }
                    if model.isLoading { loadingContent }
                    else { detailContent }
                    Spacer().frame(height: DT.Size.tabBarHeight + 24)
                }
                .frame(width: proxy.size.width)
            }
        }
        .background {
            ZStack {
                DT.Color.backgroundPrimary
                if let heroTint = model.heroTint {
                    LinearGradient(colors: [heroTint.opacity(0.4), .clear], startPoint: .top, endPoint: .bottom)
                }
            }
            .ignoresSafeArea()
            .animation(DT.Animation.motion(.easeInOut(duration: 0.4)), value: model.heroTint)
        }
        .ignoresSafeArea(edges: .top)
        .background { DetailRouteHost(bridge: routeBridge) }
        .task(id: item.id) {
            model.readKeptEpisodeCount()
        }
        // Pull down to pick up changes made elsewhere (another device, the web UI): watched
        // state, resume position, the next episode and the season's progress.
        .refreshable { await model.refreshAfterPlayback(waitForReport: false, authManager: authManager) }
        // Handoff to another device, Spotlight, and on-screen awareness: Siri and Apple
        // Intelligence can resolve "this movie" to the MediaEntity for what's on screen.
        .userActivity(ArcfinActivity.viewTitle) { activity in
            activity.title = item.name
            activity.isEligibleForHandoff = true
            // Kept out of Spotlight for a profile with an app-lock PIN, as its titles are.
            activity.isEligibleForSearch = IntentSession.credential() != nil
            activity.userInfo = ["itemID": item.id]
            activity.webpageURL = shareURL
            activity.appEntityIdentifier = EntityIdentifier(for: MediaEntity.self, identifier: item.id)
        }
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { DetailRatingMenu(model: model) }
            ToolbarItem(placement: .topBarTrailing) {
                Button { model.toggleFavorite(authManager: authManager) } label: {
                    Image(systemName: model.isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(model.isFavorite ? DT.Color.palette("F43F5E") : DT.Color.textPrimary)
                }
                .accessibilityLabel(model.isFavorite ? "Remove from favorites" : "Add to favorites")
            }
            if item.type == .movie || item.type == .episode {
                ToolbarItem(placement: .topBarTrailing) {
                    DownloadButton(item: item)
                }
            }
            if [.movie, .series, .episode].contains(item.type) {
                ToolbarItem(placement: .topBarTrailing) { DetailRouteButton(bridge: routeBridge) }
            }
            ToolbarItem(placement: .topBarTrailing) {
                DetailMoreMenu(model: model, shareItem: shareURL.map { url in
                                   AnyView(ShareLink(item: url, subject: Text(item.name), message: Text(item.name)) {
                                       Label("Share", systemImage: "square.and.arrow.up")
                                   })
                               },
                               searchSubtitles: { showSubtitleSearch = true },
                               startWatchParty: { watchParty = WatchPartyLaunch(.host(model.detail?.item ?? item, officialRating: model.detail?.officialRating)) },
                               openArcs: { arcsTitle = ArcsTitle(id: item.type == .episode ? (item.seriesId ?? item.id) : item.id) })
            }
        }
        .fullScreenCover(item: $arcsTitle) { title in
            ArcsCover(feed: .series, seriesID: title.id)
        }
        .fullScreenCover(item: $watchParty) { party in
            WatchPartyView(launch: party.launch) { request in
                model.playbackRequest = MediaDetailView.PlaybackRequest(item: request.item, startTicks: request.startTicks)
            }
        }
        .sheet(isPresented: $showSubtitleSearch) {
            NavigationStack {
                SubtitleSearchView(itemId: item.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { showSubtitleSearch = false } }
                    }
            }
            .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $openedCollection) { collection in
            CollectionDetailView(collection: collection)
        }
        .navigationDestination(item: $openedPlaylist) { LibraryDetailView(playlistItem: $0) }
        .navigationDestination(item: $selectedEpisode) { ep in
            MediaDetailView(item: ep, zoomNamespace: zoomNamespace)
        }
        .navigationDestination(item: $selectedPerson) { person in
            PersonDetailView(person: person)
        }
        .navigationDestination(item: $openedSeerrItem) { item in
            SeerrItemDetailView(item: item)
        }
        .sheet(item: $requestingSeerrItem) { item in
            SeerrRequestConfirmSheet(item: item, requestingItem: $requestingSeerrItem)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackground(.ultraThinMaterial)
        }
        .sheet(isPresented: $model.isSeasonDownloadSheetShown) {
            DownloadConfirmSheet(item: model.selectedSeason ?? item, episodes: model.episodes) {
                await model.seasonPreview(authManager: authManager, downloadManager: downloadManager)
            } onConfirm: { choice in
                model.downloadSeason(choice, authManager: authManager, downloadManager: downloadManager)
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .alert(
            "This is downloaded — play the offline copy or stream from the server?",
            isPresented: Binding(get: { model.pendingPlaybackChoice != nil }, set: { if !$0 { model.pendingPlaybackChoice = nil } })
        ) {
            Button("Play Downloaded") { model.playDownloadedCopy(downloadManager: downloadManager) }
            Button("Stream Online") { model.streamInstead() }
            Button("Cancel", role: .cancel) { model.pendingPlaybackChoice = nil }
        }
        .fullScreenCover(item: $model.offlinePlaybackTarget.playerCover, onDismiss: { Task { await model.refreshAfterPlayback(authManager: authManager) } }) { playback in
            let downloaded = playback.item
            PlayerView(download: downloaded, startPositionOverride: model.offlineStartOverride) { next in
                PlayerView.keepOrientationOnNextDisappear = true
                model.playDownloaded(next)
            }
            .id(downloaded.itemId)
        }
        .alert("Download Failed", isPresented: Binding(
            get: { model.seasonDownloadErrorMessage != nil }, set: { if !$0 { model.seasonDownloadErrorMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.seasonDownloadErrorMessage ?? "")
        }
        .onChange(of: downloadManager.errors) { _, newErrors in
            model.noteSeasonDownloadErrors(newErrors, downloadManager: downloadManager)
        }
        // The fixed wait after the player closes can beat the stop report to the server.
        .onReceive(NotificationCenter.default.publisher(for: .arcfinPlaybackReported)) { _ in
            Task { await model.refreshAfterPlayback(waitForReport: false, authManager: authManager) }
        }
        .fullScreenCover(item: $model.playbackRequest, onDismiss: playerDismissed) { request in
            PlayerView(item: request.item, startPositionTicks: request.startTicks) { next in
                PlayerView.keepOrientationOnNextDisappear = true
                model.handOver(to: next)
            }
            .id(request.item.id)
        }
        .fullScreenCover(item: $youTubeTrailer) { trailer in
            if let videoID = trailer.youTubeVideoID {
                YouTubeTrailerPlayerView(videoID: videoID, title: trailer.name ?? item.name)
            }
        }
        // A page handed another title (a link opened while one is showing) keeps its state, so
        // it would show the new title's name over the old one's details: start it over.
        .task(id: item.id) {
            if model.item.id != item.id { model = MediaDetailModel(item: item) }
            await loadPage()
        }
        // Apart from load(): the first lookup reads every collection and playlist.
        .task(id: item.id) { await model.loadContainingSets(authManager: authManager) }
        .task(id: item.tmdbId) { await model.loadAwards() }
        .onChange(of: model.selectedSeason) { _, season in
            model.showSeason(season, authManager: authManager)
        }
    }

    private func loadPage() async {
        await model.load(authManager: authManager, seerrRepo: seerrRepo, downloadManager: downloadManager,
                         trailers: trailersEnabled ? .alongside(youTubeFallback: youtubeTrailersEnabled) : .skipped,
                         seriesOpensOnSeasonInProgress: true)
    }

    private func playerDismissed() {
        if let next = model.playerDismissed(authManager: authManager, downloadManager: downloadManager) {
            selectedEpisode = next
        }
    }

    // MARK: - Loading skeleton

    private var loadingContent: some View {
        DetailOverviewSection(text: "Loading overview text that fills a few lines of placeholder content.")
            .padding(.top, DT.Spacing.md)
            .redacted(reason: .placeholder)
    }

    // MARK: - Detail content

    @ViewBuilder
    private var detailContent: some View {
        DetailPlayButton(model: model)
        if [.movie, .series, .episode].contains(item.type), WatchPartyDetailButton.isAvailable(authManager) {
            WatchPartyDetailButton { watchParty = WatchPartyLaunch(.host(model.detail?.item ?? item, officialRating: model.detail?.officialRating)) }
        }
        if model.detailFailed {
            DetailLoadFailedRow { Task { await loadPage() } }
        }
        if model.hasPlayableTrailer(trailersEnabled: trailersEnabled, youTubeTrailersEnabled: youtubeTrailersEnabled) {
            DetailTrailerButton(model: model) { youTubeTrailer = $0 }
        }

        if let d = model.detail, !d.genres.isEmpty {
            DetailGenreChips(genres: d.genres)
        }

        // Overview
        if let overview = model.detail?.item.overview ?? item.overview, !overview.isEmpty {
            DetailOverviewSection(text: overview)
        }

        // Cast
        // Review scores sit with the description, ahead of the cast.
        TitleInsights(tmdbId: model.insightsTmdbId, mediaType: MediaDetailModel.seerrMediaType(for: item), part: .ratings)
            .padding(.horizontal, DT.Spacing.pagePad)

        if let d = model.detail, !d.cast.isEmpty { DetailCastSection(cast: d.cast) { selectedPerson = $0 } }

        // Crew
        if let d = model.detail, (!d.directors.isEmpty || !d.writers.isEmpty) {
            DetailCrewSection(directors: d.directors, writers: d.writers)
        }

        if let seriesItem = model.seriesItem, item.type == .episode {
            DetailSeriesLink(series: seriesItem) { label in
                NavigationLink(value: seriesItem) { label }
            }
        }

        // Series: seasons + episodes
        if !model.seasons.isEmpty {
            DetailSeriesSection(model: model, spoilerProtection: spoilerProtection) { selectedEpisode = $0 }
        }

        ArcsBestScenes(item: item)

        // Similar / recommended
        if !model.seerrRelatedItems.isEmpty {
            DetailSeerrShelf(items: model.seerrRelatedItems, subtitle: {
                model.seerrRelatedSubtitle($0, mediaRepo: mediaRepo, seerrRepo: seerrRepo)
            }, onSelect: openSeerrRelated)
        } else if !model.similarItems.isEmpty {
            DetailTitleShelf(title: Text("More Like This"), items: model.similarItems) { rec, poster in titleLink(rec, poster) }
        }
        if let jellyfinRecommended = model.jellyfinRecommended, !jellyfinRecommended.items.isEmpty {
            DetailTitleShelf(title: Text(verbatim: jellyfinRecommended.title), items: jellyfinRecommended.items) { rec, poster in titleLink(rec, poster) }
        }
        if !model.containingCollections.isEmpty {
            DetailSetShelf(title: model.containingCollections.count == 1 ? "Collection" : "Collections", sets: model.containingCollections) { openedCollection = $0 }
        }
        if !model.containingPlaylists.isEmpty {
            DetailSetShelf(title: "In Your Playlists", sets: model.containingPlaylists) { openedPlaylist = $0 }
        }

        // Scores, where else it's streaming, and the details list. An episode's TMDB id is
        // the episode's, which Seerr's title lookups don't take, so episodes show the
        // server's details only.
        TitleInsights(tmdbId: model.insightsTmdbId, mediaType: MediaDetailModel.seerrMediaType(for: item), detail: model.detail, part: .details)
            .padding(.horizontal, DT.Spacing.pagePad)
            .padding(.top, DT.Spacing.md)
    }

    private func titleLink(_ rec: MediaItem, _ poster: PosterCard) -> some View {
        NavigationLink(value: rec) { poster }
            .buttonStyle(.plain)
            .zoomTransitionSource(id: rec.id, in: zoomNamespace)
    }

    private func openSeerrRelated(_ related: SeerrItem) {
        Task {
            switch await model.destination(forRelated: related, authManager: authManager, seerrRepo: seerrRepo) {
            case .library(let local): selectedEpisode = local
            case .seerrPage(let item): openedSeerrItem = item
            case .request(let item): requestingSeerrItem = item
            }
        }
    }
}

// MARK: - AirPlay and Cast

/// AirPlay and Cast from a title's page, where Share was: a device picked here is where Play
/// starts it. One button keeps the bar to the five icons a phone fits; with no Cast device
/// around it opens AirPlay straight away.
private struct DetailRouteButton: View {
    let bridge: RouteButtonBridge
    @AppStorage("castEnabled") private var castEnabled = true
    @State private var airPlayDevice: String? = DetailRouteButton.currentAirPlayDevice()
    private var cast: CastManager { .shared }

    var body: some View {
        Group {
            if castEnabled, cast.isCastAvailable, cast.hasDevices || cast.isConnected {
                Menu { menuContent } label: { icon }
            } else {
                Button { bridge.fireAirPlay() } label: { icon }
            }
        }
        .accessibilityLabel("AirPlay and Cast")
        .accessibilityValue(connectedDevice.map { Text("Connected to \($0)") } ?? Text(""))
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
            airPlayDevice = Self.currentAirPlayDevice()
        }
    }

    private var connectedDevice: String? {
        cast.isConnected ? cast.deviceName ?? String(localized: "TV") : airPlayDevice
    }

    private var icon: some View {
        Image(systemName: cast.isConnected ? "tv.fill" : "airplay.video")
            .foregroundStyle(connectedDevice != nil ? DT.Color.accent : DT.Color.textPrimary)
    }

    @ViewBuilder
    private var menuContent: some View {
        if cast.isConnected {
            Section(String(localized: "Casting to \(cast.deviceName ?? String(localized: "TV"))")) {
                Button(role: .destructive) { cast.endSession() } label: {
                    Label("Stop Casting", systemImage: "stop.circle")
                }
            }
        } else {
            Button { bridge.fireCast() } label: { Label("Google Cast", systemImage: "tv") }
        }
        Button { bridge.fireAirPlay() } label: {
            Label(airPlayDevice.map { String(localized: "AirPlay: \($0)") } ?? String(localized: "AirPlay"),
                  systemImage: "airplay.video")
        }
    }

    static func currentAirPlayDevice() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }?.portName
    }
}

/// The system's AirPlay and Cast buttons, out of sight, for DetailRouteButton to press.
private struct DetailRouteHost: View {
    let bridge: RouteButtonBridge
    @AppStorage("castEnabled") private var castEnabled = true

    var body: some View {
        ZStack {
            AirPlayButton(bridge: bridge)
            if castEnabled, CastManager.shared.isCastAvailable { CastButton(bridge: bridge) }
        }
        .frame(width: 1, height: 1)
        .clipped()
        .opacity(0.02)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

#Preview {
    NavigationStack {
        MediaDetailView(item: MediaItem(
            id: "1", name: "Dune: Part Two", type: .movie,
            backdropImageTags: [], productionYear: 2024, communityRating: 8.3
        ))
        .environment(MediaRepository())
        .environment(AuthManager())
    }
}
