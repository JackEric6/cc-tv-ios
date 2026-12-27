import Foundation
import SwiftUI
import Combine

struct PlaybackQualityOption: Identifiable, Hashable {
    /// “自动”选项固定标识。
    static let autoIdentifier = "auto"
    /// 选项唯一标识（这里直接使用播放地址或固定 auto id）。
    let id: String
    /// UI 展示名（如 1080p / 720p / 自动）。
    let name: String
    /// 对应播放地址。
    let url: String

    var isAuto: Bool {
        id == Self.autoIdentifier
    }

    static func auto(url: String) -> PlaybackQualityOption {
        PlaybackQualityOption(id: autoIdentifier, name: "自动", url: url)
    }
}

/// 与当前影片标题匹配到的其他影视源。
struct PlaybackSourceOption: Identifiable, Hashable {
    let source: SourceBean
    let video: Movie.Video

    var id: String { source.key.lowercased() }
}

/// 详情页 ViewModel
@MainActor
class DetailViewModel: ObservableObject {
    /// 详情信息主体。
    @Published var vodInfo: VodInfo?
    /// 加载状态。
    @Published var isLoading = false
    /// 错误提示。
    @Published var errorMessage: String?
    /// 当前选中线路。
    @Published var selectedFlag: String = ""
    /// 当前选中剧集索引。
    @Published var selectedEpisodeIndex: Int = 0
    /// 是否处于播放态。
    @Published var isPlaying = false
    /// 正在解析下一集时保留当前播放器视图，避免全屏控制器被拆除并重建。
    @Published private(set) var isResolvingPlaybackURL = false
    /// 当前实际播放地址（可能是原始地址，也可能是清晰度切换后的子流地址）。
    @Published var playUrl: String?
    /// 续播起始位置（秒）。
    @Published var resumeSeconds: Double = 0
    /// 当前可选清晰度列表。
    @Published var qualityOptions: [PlaybackQualityOption] = []
    /// 当前选中的清晰度 id。
    @Published var selectedQualityId: String = PlaybackQualityOption.autoIdentifier
    /// 按片名匹配到的可切换影视源，包含当前源。
    @Published private(set) var sourceOptions: [PlaybackSourceOption] = []
    /// 正在加载目标影视源的详情。
    @Published private(set) var isSwitchingSource = false
    /// 当前详情与播放所使用的站点条目；跨源切换后供收藏、历史和下载继续使用。
    @Published private(set) var currentVideo: Movie.Video?
    /// 按需搜索同名片源时显示加载状态。
    @Published private(set) var isDiscoveringSources = false
    @Published private(set) var hasDiscoveredSources = false
    /// 换源失败单独提示，不覆盖正在播放的播放器状态。
    @Published private(set) var sourceSwitchError: String?
    /// 播放器高频回调进度，不直接绑定 UI，避免高频刷新引发性能问题。
    private var realtimeProgressSeconds: Double = 0
    /// 当前播放器会话是否已经回传真实进度，避免旧的续播位置覆盖拖动结果。
    private var hasRealtimeProgressSnapshot = false
    /// 播放器加载续播位置时，部分内核会先回调一次 0 秒，再回调真实位置。
    /// 在短窗口内保护已恢复的位置，避免启动回调把续播状态覆盖成 0。
    private var pendingResumeProtection: (position: Double, deadline: Date)?
    /// 按线路和集索引保存的续播进度。
    private var episodeProgress: [String: Double] = [:]
    /// 起播或解析失败时已尝试过的线路，避免多个失败线路之间来回切换。
    private var attemptedPlaybackFlags = Set<String>()

    /// 数据服务与网络服务。
    private let sourceService = SourceService.shared
    private let network = NetworkManager.shared
    /// 当前清晰度列表对应的基础剧集地址。
    private var qualityBaseEpisodeURL: String = ""
    /// 清晰度解析缓存，key 为原始剧集 URL。
    private var qualityOptionCache: [String: [PlaybackQualityOption]] = [:]
    /// 清晰度解析任务，用于取消旧请求。
    private var qualityResolveTask: Task<Void, Never>?
    /// 解析令牌，防止异步结果回写到过期状态。
    private var qualityResolveToken = UUID()
    /// KKT影视播放器页解析任务，避免切换剧集后旧地址回写。
    private var playableResolveTask: Task<Void, Never>?
    private var danmakuPreloadTask: Task<Void, Never>?
    private var danmakuPrefetchTask: Task<Void, Never>?
    private var sourceDiscoveryTask: Task<Void, Never>?
    private var sourceDiscoveryToken = UUID()
    private var sourceSwitchToken = UUID()
    private var danmakuPrefetchKey: String?
    private var playableResolveToken = UUID()
    private var purifierFallbackURL: String?
    /// 净化清单播放失败时，后台重新发布同一份净化清单，绝不回退到原始广告地址。
    private var purifiedPlaybackRecoveryTask: Task<Void, Never>?
    /// 瓜子动态地址失败时，切换到本机回环代理重试一次。
    private var guaziProxyRecoveryTask: Task<Void, Never>?
    private var purifiedPlaybackRecoveryAttempts = 0
    private let maxPurifiedPlaybackRecoveryAttempts = 3
    private var activePlaybackHeaders: [String: String]?
    private var playbackStartupWatchdogTask: Task<Void, Never>?
    private var playbackStartupPosition: Double = 0
    /// 详情加载令牌，用于忽略已过期的渐进回调。
    private var detailLoadToken = UUID()
    /// 当前详情请求是否已用首批可播放数据建立过播放会话。
    private var initializedDetailLoadToken: UUID?
    private var currentSource: SourceBean?
    /// 跨资源站元数据补全任务。播放源详情先落地，补全任务只允许填写空元数据字段。
    private var metadataEnrichmentTask: Task<Void, Never>?
    private var metadataEnrichmentToken = UUID()
    /// 详情请求因断网失败时，网络恢复后只重试当前视频和当前源。
    private var networkRestoredCancellable: AnyCancellable?
    private var lastVideo: Movie.Video?
    private var shouldRetryAfterNetworkRecovery = false
    private var shouldAutoplayAfterNetworkRecovery = false
    private var lastPreferredPlaybackState: VodPlaybackState?

    /// 按视频携带的 sourceKey 严格解析实际播放源。
    /// 配置静默刷新期间，sourceBeanList 可能短暂重建，但首页仍持有当前源对象；
    /// 仅当两者 key 完全一致时才允许使用该对象，绝不回退到西瓜或其他源。
    private func resolveSource(for sourceKey: String) -> SourceBean? {
        let normalizedKey = sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else {
            return ApiConfig.shared.homeSourceBean
        }

        if let source = ApiConfig.shared.getSource(key: normalizedKey) {
            return source
        }

        if let homeSource = ApiConfig.shared.homeSourceBean,
           homeSource.key.caseInsensitiveCompare(normalizedKey) == .orderedSame {
            return homeSource
        }
        return nil
    }

    init() {
        networkRestoredCancellable = NetworkMonitor.shared.networkRestoredPublisher
            .sink { [weak self] in
                guard let self else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    NetworkManager.shared.reloadSessionForNetworkRecovery()
                    DanmuService.shared.reloadSessionForProxySetting()
                    await self.retryCurrentDetailIfNeeded(force: true)
                }
            }
    }

    /// 加载视频详情
    func loadDetail(
        video: Movie.Video,
        preferredPlaybackState: VodPlaybackState? = nil,
        autoplay: Bool = false
    ) async {
        let isDifferentVideo = lastVideo?.id != video.id || lastVideo?.sourceKey != video.sourceKey
        if isDifferentVideo {
            danmakuPrefetchTask?.cancel()
            danmakuPrefetchTask = nil
            danmakuPrefetchKey = nil
            sourceDiscoveryTask?.cancel()
            sourceDiscoveryTask = nil
            sourceDiscoveryToken = UUID()
            sourceOptions = []
            isDiscoveringSources = false
            hasDiscoveredSources = false
            sourceSwitchToken = UUID()
            isSwitchingSource = false
            sourceSwitchError = nil
        }
        // SwiftUI's task modifier runs again when a detail page reappears.
        // If this ViewModel still owns a valid playback session, keep the
        // parsed detail and playable URL. Re-fetching here resets resume state
        // and can replace the same CDN URL while the native player is being
        // reattached after navigation or fullscreen dismissal.
        let canReuseExistingPlayback = autoplay
            && lastVideo?.id == video.id
            && lastVideo?.sourceKey == video.sourceKey
            && vodInfo != nil
            && isPlaying
            && playUrl != nil
        lastVideo = video
        currentVideo = video
        shouldAutoplayAfterNetworkRecovery = autoplay
        lastPreferredPlaybackState = preferredPlaybackState
        if canReuseExistingPlayback {
            return
        }
        attemptedPlaybackFlags.removeAll()
        cancelPlaybackStartupWatchdog()
        purifiedPlaybackRecoveryTask?.cancel()
        purifiedPlaybackRecoveryTask = nil
        guaziProxyRecoveryTask?.cancel()
        guaziProxyRecoveryTask = nil
        purifiedPlaybackRecoveryAttempts = 0
        purifierFallbackURL = nil
        activePlaybackHeaders = nil
        let loadToken = UUID()
        detailLoadToken = loadToken
        initializedDetailLoadToken = nil
        episodeProgress = preferredPlaybackState?.episodeProgress ?? [:]
        if let preferredPlaybackState {
            episodeProgress[Self.playbackProgressKey(
                flag: preferredPlaybackState.flag,
                episodeIndex: preferredPlaybackState.episodeIndex
            )] = max(0, preferredPlaybackState.progressSeconds)
        }
        let sourceKey = video.sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // 海报携带了 sourceKey 时必须使用对应源，不能静默回退到首页源。
        let source = resolveSource(for: sourceKey)
        guard let source else {
            currentSource = nil
            vodInfo = nil
            playUrl = nil
            isPlaying = false
            isResolvingPlaybackURL = false
            errorMessage = SourceError.invalidResponse("未找到视频对应的数据源").localizedDescription
            shouldRetryAfterNetworkRecovery = false
            shouldAutoplayAfterNetworkRecovery = false
            lastPreferredPlaybackState = nil
            return
        }
        currentSource = source
        metadataEnrichmentTask?.cancel()
        metadataEnrichmentTask = nil
        let metadataToken = UUID()
        metadataEnrichmentToken = metadataToken
        playableResolveTask?.cancel()
        playableResolveTask = nil
        playableResolveToken = UUID()
        purifiedPlaybackRecoveryTask?.cancel()
        purifiedPlaybackRecoveryTask = nil
        guaziProxyRecoveryTask?.cancel()
        guaziProxyRecoveryTask = nil
        purifiedPlaybackRecoveryAttempts = 0

        isLoading = true
        errorMessage = nil
        shouldRetryAfterNetworkRecovery = false
        vodInfo = nil
        playUrl = nil
        isPlaying = false
        isResolvingPlaybackURL = false
        selectedFlag = ""
        selectedEpisodeIndex = 0
        resetQualityState()

        do {
            guard let info = try await sourceService.getDetail(
                sourceBean: source,
                vodId: video.id,
                preferredPlaybackFlag: preferredPlaybackState?.flag,
                onGuaziDetailProgress: { [weak self] partialInfo in
                    self?.applyDetailSnapshot(
                        partialInfo,
                        video: video,
                        source: source,
                        preferredPlaybackState: preferredPlaybackState,
                        autoplay: autoplay,
                        loadToken: loadToken
                    )
                }
            ) else {
                throw SourceError.invalidResponse("详情响应为空")
            }
            try Task.checkCancellation()
            guard detailLoadToken == loadToken else { return }
            applyDetailSnapshot(
                info,
                video: video,
                source: source,
                preferredPlaybackState: preferredPlaybackState,
                autoplay: autoplay,
                loadToken: loadToken
            )
            isLoading = false
        } catch {
            guard !(error is CancellationError) else { return }
            guard detailLoadToken == loadToken else { return }
            isLoading = false
            errorMessage = error.localizedDescription
            shouldRetryAfterNetworkRecovery = error.isNetworkConnectionError
        }
    }

    /// 首条可播线路到达时立即初始化播放器；完整详情返回时只补充数据，
    /// 不重置播放 URL、历史进度或当前集，避免首屏等待全部线路请求结束。
    private func applyDetailSnapshot(
        _ info: VodInfo,
        video: Movie.Video,
        source: SourceBean,
        preferredPlaybackState: VodPlaybackState?,
        autoplay: Bool,
        loadToken: UUID
    ) {
        guard detailLoadToken == loadToken else { return }
        let displayInfo = Self.mergeMissingMetadata(info, from: video)

        if initializedDetailLoadToken == loadToken {
            guard var currentInfo = vodInfo else { return }
            if !displayInfo.playFlags.isEmpty {
                currentInfo.playFlags = displayInfo.playFlags
            }
            for (flag, episodes) in displayInfo.playUrlMap {
                currentInfo.playUrlMap[flag] = episodes
            }
            currentInfo.name = displayInfo.name.isEmpty ? currentInfo.name : displayInfo.name
            currentInfo.pic = displayInfo.pic.isEmpty ? currentInfo.pic : displayInfo.pic
            currentInfo.note = displayInfo.note.isEmpty ? currentInfo.note : displayInfo.note
            currentInfo.year = displayInfo.year.isEmpty ? currentInfo.year : displayInfo.year
            currentInfo.area = displayInfo.area.isEmpty ? currentInfo.area : displayInfo.area
            currentInfo.typeName = displayInfo.typeName.isEmpty ? currentInfo.typeName : displayInfo.typeName
            currentInfo.director = displayInfo.director.isEmpty ? currentInfo.director : displayInfo.director
            currentInfo.actor = displayInfo.actor.isEmpty ? currentInfo.actor : displayInfo.actor
            currentInfo.des = displayInfo.des.isEmpty ? currentInfo.des : displayInfo.des
            currentInfo.doubanRating = displayInfo.doubanRating.isEmpty
                ? currentInfo.doubanRating
                : displayInfo.doubanRating

            if !currentInfo.playUrlMap[selectedFlag, default: []].isEmpty {
                currentInfo.playFlag = selectedFlag
                currentInfo.playIndex = min(
                    selectedEpisodeIndex,
                    currentInfo.playUrlMap[selectedFlag, default: []].count - 1
                )
            }
            vodInfo = currentInfo
            isLoading = false
            return
        }

        initializedDetailLoadToken = loadToken
        vodInfo = displayInfo

        // Some CMS responses advertise a play flag or episode index
        // that is not present in playUrlMap. Keep malformed state away
        // from player and episode views.
        let availableFlags = displayInfo.playFlags.filter {
            !displayInfo.playUrlMap[$0, default: []].isEmpty
        }
        let sourcePreferredFlag = PlaybackLineSelectionPolicy.preferredFlag(
            in: availableFlags,
            sourceKey: source.key,
            sourceName: source.name,
            sourceAPI: source.api
        )
        let advertisedFlag = displayInfo.playFlag.isEmpty
            ? displayInfo.playFlags.first
            : displayInfo.playFlag
        let safeFlag = sourcePreferredFlag
            ?? advertisedFlag.flatMap { availableFlags.contains($0) ? $0 : nil }
            ?? availableFlags.first
            ?? displayInfo.playFlags.first
            ?? ""
        selectedFlag = safeFlag
        vodInfo?.playFlag = safeFlag

        let safeEpisodes = displayInfo.playUrlMap[safeFlag] ?? []
        let safeIndex = safeEpisodes.isEmpty
            ? 0
            : min(max(displayInfo.playIndex, 0), safeEpisodes.count - 1)
        selectedEpisodeIndex = safeIndex
        vodInfo?.playIndex = safeIndex
        resumeSeconds = 0
        realtimeProgressSeconds = 0
        hasRealtimeProgressSnapshot = false
        pendingResumeProtection = nil
        if safeEpisodes.indices.contains(safeIndex) {
            updateQualityOptions(
                for: normalizedEpisodeURL(safeEpisodes[safeIndex].url),
                resetSelection: true
            )
        } else {
            resetQualityState()
        }

        // 续播线路优先由 GuaziService 提前请求；存在历史时直接从该集起播。
        if autoplay {
            let playbackFlag: String
            if let sourcePreferredFlag {
                playbackFlag = sourcePreferredFlag
            } else if let preferredPlaybackState,
               availableFlags.contains(preferredPlaybackState.flag),
               !(displayInfo.playUrlMap[preferredPlaybackState.flag] ?? []).isEmpty {
                playbackFlag = preferredPlaybackState.flag
            } else {
                playbackFlag = safeFlag
            }

            let playbackEpisodes = displayInfo.playUrlMap[playbackFlag] ?? []
            let playbackIndex: Int
            if let preferredPlaybackState,
               playbackFlag == preferredPlaybackState.flag,
               !playbackEpisodes.isEmpty {
                playbackIndex = min(
                    max(preferredPlaybackState.episodeIndex, 0),
                    playbackEpisodes.count - 1
                )
            } else {
                playbackIndex = 0
            }

            selectedFlag = playbackFlag
            vodInfo?.playFlag = playbackFlag
            selectedEpisodeIndex = playbackIndex
            vodInfo?.playIndex = playbackIndex
            let progress = preferredPlaybackState?.progress(
                for: playbackFlag,
                episodeIndex: playbackIndex
            ) ?? 0
            resumeSeconds = progress
            realtimeProgressSeconds = progress
            hasRealtimeProgressSnapshot = false
            pendingResumeProtection = progress > 0
                ? (position: progress, deadline: Date().addingTimeInterval(4))
                : nil

            if playbackEpisodes.indices.contains(playbackIndex) {
                let normalizedURL = normalizedEpisodeURL(playbackEpisodes[playbackIndex].url)
                if SourceService.validPlayableURL(normalizedURL) != nil {
                    updateQualityOptions(for: normalizedURL, resetSelection: true)
                    resolvePlayableURLIfNeeded(normalizedURL)
                }
            }
        }
        startMetadataEnrichment(
            originalVideo: video,
            playbackInfo: displayInfo,
            playbackSource: source,
            token: metadataEnrichmentToken
        )
        sourceOptions = [PlaybackSourceOption(source: source, video: video)]
        hasDiscoveredSources = false
        shouldRetryAfterNetworkRecovery = false
        isLoading = false
    }

    /// 用户展开影视源选择器后才查询其他站点，避免打开详情页时压占播放网络。
    func discoverAlternativeSources(force: Bool = false) {
        if force {
            hasDiscoveredSources = false
            sourceSwitchError = nil
        }
        guard !isDiscoveringSources, !hasDiscoveredSources,
              let video = currentVideo,
              let currentSource else { return }

        sourceDiscoveryTask?.cancel()
        let token = UUID()
        sourceDiscoveryToken = token
        let detailTitle = vodInfo?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = detailTitle.isEmpty ? video.name : detailTitle
        let normalizedTitle = Self.normalizeMetadataTitle(title)
        guard !normalizedTitle.isEmpty else {
            sourceOptions = [PlaybackSourceOption(source: currentSource, video: video)]
            hasDiscoveredSources = true
            return
        }

        sourceOptions = [PlaybackSourceOption(source: currentSource, video: video)]
        let candidates = ApiConfig.shared.getSearchableSources().filter {
            $0.key.caseInsensitiveCompare(currentSource.key) != .orderedSame
                && $0.isSearchable
                && $0.isSelectable
                && $0.isSupportedInSwift
                && ($0.key.caseInsensitiveCompare("guazi") == .orderedSame || $0.isHttpApi)
        }
        guard !candidates.isEmpty else {
            hasDiscoveredSources = true
            return
        }

        let sourceService = self.sourceService
        isDiscoveringSources = true
        sourceDiscoveryTask = Task { [weak self, candidates, sourceService, video, title, normalizedTitle, token] in
            let matches = await Self.searchAlternativeSources(
                candidates,
                title: title,
                normalizedTitle: normalizedTitle,
                sourceService: sourceService,
                timeoutNanoseconds: 12_000_000_000
            )
            guard !Task.isCancelled, let self, self.sourceDiscoveryToken == token else { return }

            var byKey: [String: SourceBean] = [:]
            for source in candidates {
                byKey[source.key.lowercased()] = source
            }
            var seen: Set<String> = [currentSource.key.lowercased()]
            var options = [PlaybackSourceOption(source: currentSource, video: video)]
            for match in matches {
                let key = match.sourceKey.lowercased()
                guard seen.insert(key).inserted, let source = byKey[key] else { continue }
                var matchedVideo = Movie.Video(
                    id: match.videoID,
                    name: match.name,
                    pic: match.pic,
                    note: match.note,
                    sourceKey: source.key,
                    doubanRating: match.doubanRating
                )
                matchedVideo.year = match.year
                matchedVideo.area = match.area
                matchedVideo.type = match.type
                matchedVideo.director = match.director
                matchedVideo.actor = match.actor
                matchedVideo.des = match.des
                options.append(PlaybackSourceOption(source: source, video: matchedVideo))
            }
            self.sourceOptions = options
            self.isDiscoveringSources = false
            self.hasDiscoveredSources = true
        }
    }

    func cancelAlternativeSourceDiscovery() {
        guard isDiscoveringSources else { return }
        sourceDiscoveryToken = UUID()
        sourceDiscoveryTask?.cancel()
        sourceDiscoveryTask = nil
        isDiscoveringSources = false
    }

    private struct SourceSearchMatch: Sendable {
        let sourceKey: String
        let videoID: String
        let name: String
        let pic: String
        let note: String
        let year: String
        let area: String
        let type: String
        let director: String
        let actor: String
        let des: String
        let doubanRating: String
    }

    private enum SourceSearchEvent: Sendable {
        case result(Int, SourceSearchMatch?)
        case timeout
    }

    private static func searchAlternativeSources(
        _ sources: [SourceBean],
        title: String,
        normalizedTitle: String,
        sourceService: SourceService,
        timeoutNanoseconds: UInt64
    ) async -> [SourceSearchMatch] {
        let concurrency = min(8, sources.count)
        return await withTaskGroup(of: SourceSearchEvent.self, returning: [SourceSearchMatch].self) { group in
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                return .timeout
            }
            var nextIndex = 0
            for _ in 0..<concurrency {
                let index = nextIndex
                nextIndex += 1
                group.addTask {
                    let result = await searchAlternativeSource(
                        sources[index],
                        index: index,
                        title: title,
                        normalizedTitle: normalizedTitle,
                        sourceService: sourceService
                    )
                    return .result(result.0, result.1)
                }
            }

            var indexedMatches: [(Int, SourceSearchMatch)] = []
            var pendingSources = concurrency
            while let event = await group.next() {
                guard case let .result(index, match) = event else {
                    group.cancelAll()
                    break
                }
                pendingSources -= 1
                if let match { indexedMatches.append((index, match)) }
                if nextIndex < sources.count {
                    let next = nextIndex
                    nextIndex += 1
                    pendingSources += 1
                    group.addTask {
                        let result = await searchAlternativeSource(
                            sources[next],
                            index: next,
                            title: title,
                            normalizedTitle: normalizedTitle,
                            sourceService: sourceService
                        )
                        return .result(result.0, result.1)
                    }
                }
                if pendingSources == 0 {
                    group.cancelAll()
                    break
                }
            }
            group.cancelAll()
            return indexedMatches.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func searchAlternativeSource(
        _ source: SourceBean,
        index: Int,
        title: String,
        normalizedTitle: String,
        sourceService: SourceService
    ) async -> (Int, SourceSearchMatch?) {
        guard !Task.isCancelled,
              let matches = try? await sourceService.search(sourceBean: source, keyword: title),
              let video = matches.first(where: {
                  normalizeMetadataTitle($0.name) == normalizedTitle
              }), !video.id.isEmpty else {
            return (index, nil)
        }
        return (index, SourceSearchMatch(
            sourceKey: source.key,
            videoID: video.id,
            name: video.name,
            pic: video.pic,
            note: video.note,
            year: video.year,
            area: video.area,
            type: video.type,
            director: video.director,
            actor: video.actor,
            des: video.des,
            doubanRating: video.doubanRating
        ))
    }

    /// 切换到同片的另一个影视源，并保持当前集和进度。
    /// 先获取目标源详情，成功后才替换当前播放状态；查询失败时旧播放仍可继续。
    @discardableResult
    func switchPlaybackSource(to sourceKey: String) async -> Bool {
        guard !isSwitchingSource,
              let option = sourceOptions.first(where: {
                  $0.source.key.caseInsensitiveCompare(sourceKey) == .orderedSame
              }),
              currentSource?.key.caseInsensitiveCompare(sourceKey) != .orderedSame else { return false }

        let token = UUID()
        sourceSwitchToken = token
        var progress = currentPlaybackSeconds()
        let priorEpisodeIndex = selectedEpisodeIndex
        let priorEpisodeName = currentEpisodes.indices.contains(selectedEpisodeIndex)
            ? currentEpisodes[selectedEpisodeIndex].name
            : ""
        isSwitchingSource = true
        sourceSwitchError = nil
        defer {
            if sourceSwitchToken == token {
                isSwitchingSource = false
            }
        }

        do {
            guard let loadedInfo = try await sourceService.getDetail(
                sourceBean: option.source,
                vodId: option.video.id
            ) else {
                throw SourceError.invalidResponse("目标影视源没有返回影片详情")
            }
            guard !Task.isCancelled, sourceSwitchToken == token else { return false }
            progress = max(progress, currentPlaybackSeconds())

            var targetInfo = Self.mergeMissingMetadata(loadedInfo, from: option.video)
            targetInfo.id = option.video.id
            targetInfo.sourceKey = option.source.key
            let availableFlags = targetInfo.playFlags.filter {
                !targetInfo.playUrlMap[$0, default: []].isEmpty
            }
            guard !availableFlags.isEmpty else {
                throw SourceError.invalidResponse("目标影视源没有可播放线路")
            }
            let targetFlag = availableFlags.contains(selectedFlag)
                ? selectedFlag
                : PlaybackLineSelectionPolicy.preferredFlag(
                    in: availableFlags,
                    sourceKey: option.source.key,
                    sourceName: option.source.name,
                    sourceAPI: option.source.api
                ) ?? availableFlags[0]
            let episodes = targetInfo.playUrlMap[targetFlag, default: []]
            guard !episodes.isEmpty else {
                throw SourceError.invalidResponse("目标影视源没有可播放剧集")
            }
            let matchedIndex = priorEpisodeName.isEmpty ? nil : episodes.firstIndex(where: {
                Self.normalizeMetadataTitle($0.name) == Self.normalizeMetadataTitle(priorEpisodeName)
            })
            let targetEpisodeIndex = matchedIndex ?? min(max(priorEpisodeIndex, 0), episodes.count - 1)
            let targetEpisode = episodes[targetEpisodeIndex]
            let normalizedURL = normalizedEpisodeURL(targetEpisode.url)
            guard SourceService.validPlayableURL(normalizedURL) != nil else {
                throw SourceError.invalidPlayableURL(targetEpisode.url)
            }

            // 目标详情已准备好后再提交切换，阻止旧异步解析任务覆盖新源状态。
            metadataEnrichmentTask?.cancel()
            metadataEnrichmentTask = nil
            detailLoadToken = UUID()
            initializedDetailLoadToken = detailLoadToken
            metadataEnrichmentToken = UUID()
            playableResolveTask?.cancel()
            playableResolveTask = nil
            playableResolveToken = UUID()
            purifiedPlaybackRecoveryTask?.cancel()
            purifiedPlaybackRecoveryTask = nil
            guaziProxyRecoveryTask?.cancel()
            guaziProxyRecoveryTask = nil
            danmakuPreloadTask?.cancel()
            danmakuPreloadTask = nil
            danmakuPrefetchTask?.cancel()
            danmakuPrefetchTask = nil
            danmakuPrefetchKey = nil
            cancelPlaybackStartupWatchdog()
            purifierFallbackURL = nil
            activePlaybackHeaders = nil
            purifiedPlaybackRecoveryAttempts = 0
            attemptedPlaybackFlags.removeAll()

            var targetVideo = option.video
            if Self.isBlank(targetVideo.pic) { targetVideo.pic = targetInfo.pic }
            if Self.isBlank(targetVideo.note) { targetVideo.note = targetInfo.note }
            if Self.isBlank(targetVideo.year) { targetVideo.year = targetInfo.year }
            if Self.isBlank(targetVideo.area) { targetVideo.area = targetInfo.area }
            if Self.isBlank(targetVideo.type) { targetVideo.type = targetInfo.typeName }
            if Self.isBlank(targetVideo.director) { targetVideo.director = targetInfo.director }
            if Self.isBlank(targetVideo.actor) { targetVideo.actor = targetInfo.actor }
            if Self.isBlank(targetVideo.des) { targetVideo.des = targetInfo.des }
            if Self.isBlank(targetVideo.doubanRating) { targetVideo.doubanRating = targetInfo.doubanRating }
            targetVideo.sourceKey = option.source.key

            currentSource = option.source
            lastVideo = targetVideo
            currentVideo = targetVideo
            vodInfo = targetInfo
            selectedFlag = targetFlag
            selectedEpisodeIndex = targetEpisodeIndex
            vodInfo?.playFlag = targetFlag
            vodInfo?.playIndex = targetEpisodeIndex
            resumeSeconds = progress
            realtimeProgressSeconds = progress
            hasRealtimeProgressSnapshot = false
            pendingResumeProtection = progress > 0
                ? (position: progress, deadline: Date().addingTimeInterval(4))
                : nil
            // The old source's other episode indexes may not map to the new source.
            // Keep the current episode position and require fresh progress for its episodes.
            episodeProgress.removeAll()
            episodeProgress[Self.playbackProgressKey(flag: targetFlag, episodeIndex: targetEpisodeIndex)] = progress
            updateQualityOptions(for: normalizedURL, resetSelection: true)
            isPlaying = true
            isResolvingPlaybackURL = true
            shouldAutoplayAfterNetworkRecovery = true
            shouldRetryAfterNetworkRecovery = false
            errorMessage = nil
            resolvePlayableURLIfNeeded(normalizedURL)
            startMetadataEnrichment(
                originalVideo: targetVideo,
                playbackInfo: targetInfo,
                playbackSource: option.source,
                token: metadataEnrichmentToken
            )
            var reorderedOptions = sourceOptions.filter {
                $0.source.key.caseInsensitiveCompare(option.source.key) != .orderedSame
            }
            reorderedOptions.insert(PlaybackSourceOption(source: option.source, video: targetVideo), at: 0)
            sourceOptions = reorderedOptions
            return true
        } catch {
            guard sourceSwitchToken == token else { return false }
            sourceSwitchError = error.localizedDescription
            return false
        }
    }

    /// 网络恢复后重新验证当前详情源；只恢复此前因网络失败的请求。
    func retryCurrentDetailIfNeeded(force: Bool = false) async {
        guard (force || shouldRetryAfterNetworkRecovery),
              !isLoading,
              !isResolvingPlaybackURL,
              let video = lastVideo else { return }

        let shouldAutoplay = shouldAutoplayAfterNetworkRecovery || vodInfo != nil
        shouldRetryAfterNetworkRecovery = false
        errorMessage = nil

        if vodInfo != nil,
           currentEpisodes.indices.contains(selectedEpisodeIndex) {
            let episodeURL = normalizedEpisodeURL(currentEpisodes[selectedEpisodeIndex].url)
            if SourceService.validPlayableURL(episodeURL) != nil {
                shouldAutoplayAfterNetworkRecovery = true
                resolvePlayableURLIfNeeded(episodeURL)
                return
            }
        }

        let state: VodPlaybackState?
        if vodInfo != nil {
            state = playbackState(progressOverride: currentPlaybackSeconds())
        } else {
            state = lastPreferredPlaybackState
        }
        await loadDetail(
            video: video,
            preferredPlaybackState: state,
            autoplay: shouldAutoplay
        )
    }

    /// 在实际播放源详情成功后，异步从其他可搜索源补全缺失元数据。
    /// 跨源结果绝不参与播放线路、集数或地址构建。
    private func startMetadataEnrichment(
        originalVideo: Movie.Video,
        playbackInfo: VodInfo,
        playbackSource: SourceBean,
        token: UUID
    ) {
        guard playbackSource.key.caseInsensitiveCompare("guazi") != .orderedSame else { return }
        let title = originalVideo.name.isEmpty ? playbackInfo.name : originalVideo.name
        let normalizedTitle = Self.normalizeMetadataTitle(title)
        guard !normalizedTitle.isEmpty else { return }
        guard Self.needsMetadataEnrichment(playbackInfo) else { return }

        let sources = ApiConfig.shared.getSearchableSources().filter {
            $0.key != playbackSource.key
                && $0.isSupportedInSwift
                && $0.isHttpApi
        }
        guard !sources.isEmpty else { return }

        let sourceService = self.sourceService
        metadataEnrichmentTask = Task { [weak self, sourceService, sources, title, normalizedTitle, playbackSource, playbackInfo, token] in
            let candidates = await Self.fetchMetadataCandidates(
                searchKeyword: title,
                normalizedTitle: normalizedTitle,
                sources: sources,
                sourceService: sourceService
            )
            guard !Task.isCancelled, let self else { return }
            for candidate in candidates {
                guard !Task.isCancelled else { return }
                self.mergeMetadata(
                    from: candidate,
                    playbackSource: playbackSource,
                    playbackInfo: playbackInfo,
                    token: token
                )
            }
        }
    }

    private static func fetchMetadataCandidates(
        searchKeyword: String,
        normalizedTitle: String,
        sources: [SourceBean],
        sourceService: SourceService
    ) async -> [VodInfo] {
        let maxConcurrent = min(8, sources.count)
        return await withTaskGroup(of: VodInfo?.self, returning: [VodInfo].self) { group in
            var nextIndex = 0
            var candidates: [VodInfo] = []
            for _ in 0..<maxConcurrent {
                let source = sources[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.fetchMetadata(
                        source: source,
                        searchKeyword: searchKeyword,
                        normalizedTitle: normalizedTitle,
                        sourceService: sourceService
                    )
                }
            }

            while let candidate = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return []
                }
                if let candidate { candidates.append(candidate) }

                guard !Task.isCancelled, nextIndex < sources.count else { continue }
                let source = sources[nextIndex]
                nextIndex += 1
                group.addTask {
                    await Self.fetchMetadata(
                        source: source,
                        searchKeyword: searchKeyword,
                        normalizedTitle: normalizedTitle,
                        sourceService: sourceService
                    )
                }
            }
            group.cancelAll()
            return candidates
        }
    }

    /// 先用搜索结果锁定同名条目，再获取该源详情；失败时回退到搜索条目本身。
    private static func fetchMetadata(
        source: SourceBean,
        searchKeyword: String,
        normalizedTitle: String,
        sourceService: SourceService
    ) async -> VodInfo? {
        guard !Task.isCancelled else { return nil }
        guard let videos = try? await sourceService.search(sourceBean: source, keyword: searchKeyword),
              let match = videos.first(where: {
                  normalizeMetadataTitle($0.name) == normalizedTitle
              }),
              !match.id.isEmpty else { return nil }
        guard !Task.isCancelled else { return nil }

        if let detail = try? await sourceService.getDetail(sourceBean: source, vodId: match.id) {
            return detail
        }

        return VodInfo.from(video: match, playFrom: "", playUrl: "")
    }

    private static func mergeMissingMetadata(_ info: VodInfo, from video: Movie.Video) -> VodInfo {
        var merged = info
        if isBlank(merged.name), !isBlank(video.name) { merged.name = video.name }
        if isBlank(merged.pic), !isBlank(video.pic) { merged.pic = video.pic }
        if isBlank(merged.note), !isBlank(video.note) { merged.note = video.note }
        if isBlank(merged.year), !isBlank(video.year) { merged.year = video.year }
        if isBlank(merged.area), !isBlank(video.area) { merged.area = video.area }
        if isBlank(merged.typeName), !isBlank(video.type) { merged.typeName = video.type }
        if isBlank(merged.director), !isBlank(video.director) { merged.director = video.director }
        if isBlank(merged.actor), !isBlank(video.actor) { merged.actor = video.actor }
        if isBlank(merged.des), !isBlank(video.des) { merged.des = video.des }
        if isBlank(merged.doubanRating), !isBlank(video.doubanRating) {
            merged.doubanRating = video.doubanRating
        }
        return merged
    }

    /// 只覆盖空的展示元数据，明确不触碰任何播放字段。
    private func mergeMetadata(
        from candidate: VodInfo,
        playbackSource: SourceBean,
        playbackInfo: VodInfo,
        token: UUID
    ) {
        guard metadataEnrichmentToken == token,
              currentSource?.key == playbackSource.key,
              let current = vodInfo,
              current.sourceKey == playbackInfo.sourceKey,
              current.id == playbackInfo.id else { return }

        var merged = current
        if Self.isBlank(merged.pic), !Self.isBlank(candidate.pic) { merged.pic = candidate.pic }
        if Self.isBlank(merged.note), !Self.isBlank(candidate.note) { merged.note = candidate.note }
        if Self.isBlank(merged.year), !Self.isBlank(candidate.year) { merged.year = candidate.year }
        if Self.isBlank(merged.area), !Self.isBlank(candidate.area) { merged.area = candidate.area }
        if Self.isBlank(merged.typeName), !Self.isBlank(candidate.typeName) { merged.typeName = candidate.typeName }
        if Self.isBlank(merged.director), !Self.isBlank(candidate.director) { merged.director = candidate.director }
        if Self.isBlank(merged.actor), !Self.isBlank(candidate.actor) { merged.actor = candidate.actor }
        if Self.isBlank(merged.des), !Self.isBlank(candidate.des) { merged.des = candidate.des }
        if Self.isBlank(merged.doubanRating), !Self.isBlank(candidate.doubanRating) {
            merged.doubanRating = candidate.doubanRating
        }

        // 只发布元数据字段的合并结果；play*、sourceKey、id 完全保留当前播放源值。
        vodInfo = merged
    }

    private static func needsMetadataEnrichment(_ info: VodInfo) -> Bool {
        isBlank(info.pic) || isBlank(info.note) || isBlank(info.year) || isBlank(info.area)
            || isBlank(info.typeName) || isBlank(info.director) || isBlank(info.actor)
            || isBlank(info.des) || isBlank(info.doubanRating)
    }

    private static func isBlank(_ value: String) -> Bool {
        value
            .replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private static func normalizeMetadataTitle(_ title: String) -> String {
        let decoded = title
            .replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
        let scalars = decoded.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars)).lowercased()
    }

    /// 选择线路
    func selectFlag(_ flag: String) {
        selectFlag(flag, automaticFailover: false)
    }

    private func selectFlag(_ flag: String, automaticFailover: Bool) {
        guard selectedFlag != flag else { return }
        if !automaticFailover {
            attemptedPlaybackFlags.removeAll()
        }
        let shouldContinuePlayback = isPlaying || playableResolveTask != nil
        let currentIndex = selectedEpisodeIndex
        rememberCurrentEpisodeProgress()

        let episodes = vodInfo?.playUrlMap[flag] ?? []
        guard !episodes.isEmpty else {
            selectedFlag = flag
            vodInfo?.playFlag = flag
            selectedEpisodeIndex = 0
            vodInfo?.playIndex = 0
            resumeSeconds = 0
            realtimeProgressSeconds = 0
            hasRealtimeProgressSnapshot = false
            pendingResumeProtection = nil
            resetQualityState()
            activePlaybackHeaders = nil
            playableResolveTask?.cancel()
            playableResolveTask = nil
            playableResolveToken = UUID()
            playUrl = nil
            isPlaying = false
            isResolvingPlaybackURL = false
            return
        }

        let targetIndex = min(max(currentIndex, 0), episodes.count - 1)
        let progress = episodeProgress[Self.playbackProgressKey(flag: flag, episodeIndex: targetIndex)] ?? 0
        selectedFlag = flag
        vodInfo?.playFlag = flag
        resumeSeconds = progress
        realtimeProgressSeconds = progress
        hasRealtimeProgressSnapshot = false
        pendingResumeProtection = progress > 0
            ? (position: progress, deadline: Date().addingTimeInterval(4))
            : nil

        selectedEpisodeIndex = targetIndex
        vodInfo?.playIndex = targetIndex
        let episodeURL = episodes[targetIndex].url
        let normalizedURL = normalizedEpisodeURL(episodeURL)
        updateQualityOptions(for: normalizedURL, resetSelection: true)

        // 播放中切线路时，立即切换到新线路对应剧集
        if shouldContinuePlayback {
            resolvePlayableURLIfNeeded(normalizedURL)
        }
    }

    /// 选择剧集并播放
    func selectEpisode(index: Int) {
        guard index >= 0, index < currentEpisodes.count else { return }
        guard selectedEpisodeIndex != index || !isPlaying else { return }
        attemptedPlaybackFlags.removeAll()
        rememberCurrentEpisodeProgress()
        selectedEpisodeIndex = index
        vodInfo?.playIndex = index
        let progress = episodeProgress[Self.playbackProgressKey(flag: selectedFlag, episodeIndex: index)] ?? 0
        resumeSeconds = progress
        realtimeProgressSeconds = progress
        hasRealtimeProgressSnapshot = false
        pendingResumeProtection = progress > 0
            ? (position: progress, deadline: Date().addingTimeInterval(4))
            : nil

        if let episode = vodInfo?.currentEpisode {
            let normalizedURL = normalizedEpisodeURL(episode.url)
            guard SourceService.validPlayableURL(normalizedURL) != nil else {
                playUrl = nil
                isPlaying = false
                isResolvingPlaybackURL = false
                errorMessage = SourceError.invalidPlayableURL(episode.url).localizedDescription
                return
            }
            // 仅当剧集 URL 变化时重置清晰度选择。
            let shouldResetQuality = qualityBaseEpisodeURL != normalizedURL
            updateQualityOptions(for: normalizedURL, resetSelection: shouldResetQuality)
            resolvePlayableURLIfNeeded(normalizedURL)
        }
    }

    /// 应用历史续播状态并自动继续播放
    func applyPlaybackState(_ state: VodPlaybackState) {
        guard let info = vodInfo, !info.playFlags.isEmpty else { return }
        attemptedPlaybackFlags.removeAll()

        let fallbackFlag = info.playFlag.isEmpty ? info.playFlags[0] : info.playFlag
        let targetFlag = info.playFlags.contains(state.flag) ? state.flag : fallbackFlag

        selectedFlag = targetFlag
        vodInfo?.playFlag = targetFlag

        let episodes = vodInfo?.playUrlMap[targetFlag] ?? []
        guard !episodes.isEmpty else { return }

        let targetIndex = min(max(state.episodeIndex, 0), episodes.count - 1)
        selectedEpisodeIndex = targetIndex
        vodInfo?.playIndex = targetIndex

        episodeProgress = state.episodeProgress
        let progress = state.progress(for: targetFlag, episodeIndex: targetIndex)
        episodeProgress[Self.playbackProgressKey(flag: targetFlag, episodeIndex: targetIndex)] = progress
        resumeSeconds = progress
        realtimeProgressSeconds = progress
        hasRealtimeProgressSnapshot = false
        pendingResumeProtection = progress > 0
            ? (position: progress, deadline: Date().addingTimeInterval(4))
            : nil
        let episodeURL = normalizedEpisodeURL(episodes[targetIndex].url)
        guard SourceService.validPlayableURL(episodeURL) != nil else {
            playUrl = nil
            isPlaying = false
            isResolvingPlaybackURL = false
            errorMessage = SourceError.invalidPlayableURL(episodes[targetIndex].url).localizedDescription
            return
        }
        updateQualityOptions(for: episodeURL, resetSelection: true)
        resolvePlayableURLIfNeeded(episodeURL)
    }

    /// 选择清晰度
    func selectQuality(_ option: PlaybackQualityOption) {
        guard qualityOptions.contains(option) else { return }
        attemptedPlaybackFlags.removeAll()
        selectedQualityId = option.id
        guard isPlaying else { return }

        // “自动”使用基础剧集地址；其他选项使用对应变体地址。
        let targetURL = option.url.isEmpty ? qualityBaseEpisodeURL : option.url
        guard let validURL = SourceService.validPlayableURL(targetURL), playUrl != validURL else { return }

        let progress = max(currentPlaybackSeconds(), 0)
        resumeSeconds = progress
        realtimeProgressSeconds = progress
        cancelPlaybackStartupWatchdog()
        purifiedPlaybackRecoveryTask?.cancel()
        purifiedPlaybackRecoveryTask = nil
        guaziProxyRecoveryTask?.cancel()
        guaziProxyRecoveryTask = nil
        purifiedPlaybackRecoveryAttempts = 0
        purifierFallbackURL = nil
        playUrl = validURL
    }

    /// 播放器时间回调
    func updatePlaybackProgress(seconds: Double) {
        guard seconds.isFinite,
              seconds >= 0,
              seconds <= VodPlaybackState.maximumPlaybackPosition else { return }
        if let pending = pendingResumeProtection {
            if Date() < pending.deadline, seconds + 1 < pending.position {
                return
            }
            pendingResumeProtection = nil
        }
        if playbackStartupWatchdogTask != nil,
           seconds >= playbackStartupPosition + PlaybackStartupFallbackPolicy.requiredProgressAdvance {
            cancelPlaybackStartupWatchdog()
        }
        realtimeProgressSeconds = max(seconds, 0)
        hasRealtimeProgressSnapshot = true
        rememberCurrentEpisodeProgress()
    }

    /// 当前实时进度（不触发 UI 高频刷新）
    func currentPlaybackSeconds() -> Double {
        VodPlaybackState.normalizedProgress(
            hasRealtimeProgressSnapshot ? realtimeProgressSeconds : max(realtimeProgressSeconds, resumeSeconds)
        )
    }

    /// 仅在必要时同步快照到可观察状态
    func commitPlaybackProgressSnapshot() {
        let snapshot = max(currentPlaybackSeconds(), 0)
        if abs(snapshot - resumeSeconds) >= 1 {
            resumeSeconds = snapshot
        }
        rememberCurrentEpisodeProgress(progress: snapshot)
    }

    /// 当前播放状态与完整分集进度账本，用于历史记录落盘。
    func playbackState(progressOverride: Double? = nil) -> VodPlaybackState {
        let progress = VodPlaybackState.normalizedProgress(progressOverride ?? currentPlaybackSeconds())
        var state = VodPlaybackState(
            flag: selectedFlag,
            episodeIndex: selectedEpisodeIndex,
            progressSeconds: progress,
            episodeProgress: episodeProgress
        )
        state.setProgress(progress, flag: selectedFlag, episodeIndex: selectedEpisodeIndex)
        return state
    }

    private func rememberCurrentEpisodeProgress(progress: Double? = nil) {
        guard selectedEpisodeIndex >= 0, !selectedFlag.isEmpty else { return }
        let value = VodPlaybackState.normalizedProgress(progress ?? currentPlaybackSeconds())
        episodeProgress[Self.playbackProgressKey(flag: selectedFlag, episodeIndex: selectedEpisodeIndex)] = value
    }

    private static func playbackProgressKey(flag: String, episodeIndex: Int) -> String {
        VodPlaybackState.progressKey(flag: flag, episodeIndex: episodeIndex)
    }

    /// 播放下一集
    func playNext() -> Bool {
        guard let info = vodInfo else { return false }
        let episodes = info.currentEpisodes
        if selectedEpisodeIndex + 1 < episodes.count {
            selectEpisode(index: selectedEpisodeIndex + 1)
            return true
        }
        return false
    }

    /// 播放上一集
    func playPrevious() -> Bool {
        if selectedEpisodeIndex > 0 {
            selectEpisode(index: selectedEpisodeIndex - 1)
            return true
        }
        return false
    }

    /// 当前剧集列表
    var currentEpisodes: [VodInfo.Episode] {
        vodInfo?.playUrlMap[selectedFlag] ?? []
    }

    /// 可选线路列表
    var flags: [String] {
        vodInfo?.playFlags ?? []
    }

    /// 是否存在可选清晰度
    var hasQualityChoices: Bool {
        qualityOptions.count > 1
    }

    private func selectedPlayableURL(fallback: String) -> String? {
        // 若当前清晰度存在有效 URL，则优先使用；否则回退剧集原始地址。
        let selected = qualityOptions.first(where: { $0.id == selectedQualityId })?.url
        if let selected, let validURL = SourceService.validPlayableURL(selected) {
            return validURL
        }
        return SourceService.validPlayableURL(fallback)
    }

    /// 直链立即交给播放器；网页型播放地址先解析，解析完成后才创建播放器。
    /// 解析请求绑定当前源、线路、剧集和令牌，避免旧任务回写新集。
    private func resolvePlayableURLIfNeeded(_ episodeURL: String) {
        guard let source = currentSource else { return }
        let normalized = normalizedEpisodeURL(episodeURL)
        guard SourceService.validPlayableURL(normalized) != nil else {
            playUrl = nil
            isPlaying = false
            errorMessage = SourceError.invalidPlayableURL(episodeURL).localizedDescription
            isResolvingPlaybackURL = false
            return
        }

        preloadDanmakuForCurrentEpisode()

        errorMessage = nil
        shouldRetryAfterNetworkRecovery = false
        shouldAutoplayAfterNetworkRecovery = true
        let keepCurrentPlayerMounted = isPlaying && playUrl != nil
        playableResolveTask?.cancel()
        playableResolveTask = nil
        let token = UUID()
        playableResolveToken = token
        let requestSourceKey = source.key
        let requestFlag = selectedFlag
        let requestEpisodeIndex = selectedEpisodeIndex
        cancelPlaybackStartupWatchdog()
        purifiedPlaybackRecoveryTask?.cancel()
        purifiedPlaybackRecoveryTask = nil
        guaziProxyRecoveryTask?.cancel()
        guaziProxyRecoveryTask = nil
        purifiedPlaybackRecoveryAttempts = 0
        purifierFallbackURL = nil
        activePlaybackHeaders = nil

        guard !isDirectPlayableURL(normalized, for: source) else {
            guard let selectedURL = selectedPlayableURL(fallback: normalized) else {
                playUrl = nil
                isPlaying = false
                isResolvingPlaybackURL = false
                return
            }
            isResolvingPlaybackURL = true
            playableResolveTask = Task { [weak self, source, selectedURL, token, requestSourceKey, requestFlag, requestEpisodeIndex, normalized] in
                guard let self else { return }
                let headers = self.playbackHeaders(for: source, mediaURL: selectedURL)
                let prepared = await M3U8Purifier.shared.prepare(
                    urlString: selectedURL,
                    headers: headers,
                    sourceKey: source.key
                )
                guard !Task.isCancelled,
                      self.playableResolveToken == token,
                      self.currentSource?.key == requestSourceKey,
                      self.selectedFlag == requestFlag,
                      self.selectedEpisodeIndex == requestEpisodeIndex else { return }
                self.activePlaybackHeaders = headers
                self.purifierFallbackURL = prepared.didPurify ? selectedURL : nil
                self.purifiedPlaybackRecoveryAttempts = 0
                self.playUrl = prepared.url
                self.isPlaying = true
                self.isResolvingPlaybackURL = false
                self.armPlaybackStartupWatchdog(
                    preparedURL: prepared.url,
                    fallbackURL: prepared.didPurify ? selectedURL : nil,
                    token: token
                )
            }
            return
        }

        // 非直链地址可能是 /play/、/share/ 等 HTML 页面，绝不能先交给
        // KSPlayer；切集时保留已暂停的播放器视图，直到新地址解析完成后原位替换。
        isResolvingPlaybackURL = true
        if !keepCurrentPlayerMounted {
            playUrl = nil
            isPlaying = false
        }
        playableResolveTask = Task { [weak self, source, normalized, token, requestSourceKey, requestFlag, requestEpisodeIndex] in
            guard let self else { return }
            let resolution: ResolvedPlaybackMedia
            do {
                resolution = try await self.sourceService.resolvePlayableMedia(sourceBean: source, url: normalized)
            } catch {
                guard !Task.isCancelled,
                      self.playableResolveToken == token,
                      self.currentSource?.key == requestSourceKey,
                      self.selectedFlag == requestFlag,
                      self.selectedEpisodeIndex == requestEpisodeIndex else { return }
                if self.advancePlaybackRouteAfterFailure() { return }
                self.playUrl = nil
                self.isPlaying = false
                self.isResolvingPlaybackURL = false
                self.errorMessage = error.localizedDescription
                self.shouldRetryAfterNetworkRecovery = error.isNetworkConnectionError
                return
            }
            guard !Task.isCancelled else { return }
            guard self.playableResolveToken == token,
                  self.currentSource?.key == requestSourceKey,
                  self.selectedFlag == requestFlag,
                  self.selectedEpisodeIndex == requestEpisodeIndex else { return }

            let finalURL = KktvsResponseNormalizer.normalizeMediaURL(resolution.url)
            guard let validURL = SourceService.validPlayableURL(finalURL) else {
                if self.advancePlaybackRouteAfterFailure() { return }
                self.playUrl = nil
                self.isPlaying = false
                self.isResolvingPlaybackURL = false
                self.errorMessage = SourceError.invalidPlayableURL(finalURL).localizedDescription
                return
            }
            self.updateQualityOptions(for: validURL, resetSelection: true)
            let prepared = await M3U8Purifier.shared.prepare(
                urlString: validURL,
                headers: resolution.headers,
                sourceKey: source.key
            )
            guard !Task.isCancelled,
                  self.playableResolveToken == token,
                  self.currentSource?.key == requestSourceKey,
                  self.selectedFlag == requestFlag,
                  self.selectedEpisodeIndex == requestEpisodeIndex else { return }
            self.activePlaybackHeaders = resolution.headers
            self.purifierFallbackURL = prepared.didPurify ? validURL : nil
            self.purifiedPlaybackRecoveryAttempts = 0
            self.playUrl = prepared.url
            self.isPlaying = true
            self.isResolvingPlaybackURL = false
            self.errorMessage = nil
            self.shouldRetryAfterNetworkRecovery = false
            self.armPlaybackStartupWatchdog(
                preparedURL: prepared.url,
                fallbackURL: prepared.didPurify ? validURL : nil,
                token: token
            )
        }
    }

    private func preloadDanmakuForCurrentEpisode() {
        #if os(iOS)
        danmakuPreloadTask?.cancel()
        danmakuPreloadTask = nil
        guard DanmakuDisplaySettings.load().enabled else { return }
        let title = (vodInfo?.name ?? lastVideo?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let episode = (vodInfo?.currentEpisode?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !episode.isEmpty else { return }

        let currentIndex = selectedEpisodeIndex
        let episodes = currentEpisodes
        let prefetchKey = DanmakuCacheKey.make(title: title, episode: episodes.first?.name ?? "")
            ?? "\(title.lowercased())"
        danmakuPreloadTask = Task { @MainActor [weak self] in
            let cues = await DanmuService.shared.loadCues(title: title, episode: episode)
            guard !Task.isCancelled, !cues.isEmpty, currentIndex == 0 else { return }
            self?.prefetchFollowingDanmaku(
                title: title,
                episodes: episodes,
                cacheKey: prefetchKey
            )
        }
        #endif
    }

    #if os(iOS)
    /// 首集弹幕成功后，后台预取后续剧集。DanmuService 自带按片名/集数
    /// 的持久化跨源缓存，网络短暂可用时即可把后续集缓存下来。
    private func prefetchFollowingDanmaku(
        title: String,
        episodes: [VodInfo.Episode],
        cacheKey: String
    ) {
        guard episodes.count > 1, danmakuPrefetchKey != cacheKey else { return }
        danmakuPrefetchTask?.cancel()
        danmakuPrefetchKey = cacheKey
        let followingEpisodes = Array(episodes.dropFirst())
        danmakuPrefetchTask = Task { @MainActor in
            let batchSize = 3
            for start in stride(from: 0, to: followingEpisodes.count, by: batchSize) {
                guard !Task.isCancelled else { return }
                let batch = followingEpisodes[start..<min(start + batchSize, followingEpisodes.count)]
                await withTaskGroup(of: Void.self) { group in
                    for item in batch {
                        group.addTask {
                            guard !Task.isCancelled else { return }
                            _ = await DanmuService.shared.loadCues(
                                title: title,
                                episode: item.name
                            )
                        }
                    }
                    await group.waitForAll()
                }
            }
        }
    }
    #endif

    var currentPlaybackHeaders: [String: String] {
        guard let source = currentSource, let mediaURL = currentResolvedMediaURL else { return [:] }
        if let activePlaybackHeaders { return activePlaybackHeaders }
        return playbackHeaders(for: source, mediaURL: mediaURL)
    }

    var currentResolvedMediaURL: String? {
        guard playUrl != nil else { return nil }
        return purifierFallbackURL ?? playUrl
    }

    func playbackHeaders(forPlayableURL mediaURL: String) -> [String: String] {
        if let activePlaybackHeaders { return activePlaybackHeaders }
        guard let source = currentSource else { return [:] }
        return playbackHeaders(for: source, mediaURL: mediaURL)
    }

    private func playbackHeaders(for source: SourceBean, mediaURL: String) -> [String: String] {
        if source.key.caseInsensitiveCompare("guazi") == .orderedSame {
            return GuaziPlaybackRequest.playbackHeaders
        }
        return sourceService.playbackHeaders(for: source, mediaURL: mediaURL)
    }

    func recoverFromPlaybackFailure() {
        if purifierFallbackURL != nil {
            recoverFromPurifiedPlaybackFailure()
            return
        }
        if recoverGuaziPlaybackViaProxy() {
            return
        }
        guard !advancePlaybackRouteAfterFailure() else { return }
        cancelPlaybackStartupWatchdog()
        playUrl = nil
        isPlaying = false
        isResolvingPlaybackURL = false
        let diagnostic = PlaybackFailureDiagnosticStore.consume()
        if let diagnostic {
            errorMessage = "当前影片的所有播放线路均失败，请更换片源或稍后重试。\(diagnostic)"
        } else {
            errorMessage = "当前影片的所有播放线路均失败，请更换片源或稍后重试"
        }
    }

    /// 瓜子直连 CDN 在播放器侧失败时，改用 Android 同款的本机回环路由。
    /// 回环地址本身不承载媒体，只负责在播放器发起请求时重新获取动态 CDN 地址，
    /// 因此不会把旧的失效地址继续交给播放器。
    @discardableResult
    private func recoverGuaziPlaybackViaProxy() -> Bool {
        guard currentSource?.key.caseInsensitiveCompare("guazi") == .orderedSame,
              guaziProxyRecoveryTask == nil,
              let episode = currentEpisodes[safe: selectedEpisodeIndex],
              let request = GuaziPlaybackRequest(url: episode.url),
              !isGuaziProxyURL(playUrl) else {
            return false
        }

        let token = playableResolveToken
        let flag = selectedFlag
        let index = selectedEpisodeIndex
        isResolvingPlaybackURL = true
        cancelPlaybackStartupWatchdog()
        guaziProxyRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let port = try await GuaziPlaybackProxy.shared.startIfNeeded()
                guard !Task.isCancelled,
                      self.playableResolveToken == token,
                      self.selectedFlag == flag,
                      self.selectedEpisodeIndex == index,
                      self.currentSource?.key.caseInsensitiveCompare("guazi") == .orderedSame else {
                    self.guaziProxyRecoveryTask = nil
                    return
                }
                self.activePlaybackHeaders = GuaziPlaybackRequest.playbackHeaders
                self.purifierFallbackURL = nil
                self.playUrl = request.url(port: port)
                self.isPlaying = true
                self.isResolvingPlaybackURL = false
                self.errorMessage = nil
                self.shouldRetryAfterNetworkRecovery = false
                self.guaziProxyRecoveryTask = nil
                self.armPlaybackStartupWatchdog(
                    preparedURL: request.url(port: port),
                    fallbackURL: nil,
                    token: token
                )
            } catch {
                self.guaziProxyRecoveryTask = nil
                self.isResolvingPlaybackURL = false
                self.errorMessage = error.localizedDescription
                self.shouldRetryAfterNetworkRecovery = error.isNetworkConnectionError
            }
        }
        return true
    }

    private func isGuaziProxyURL(_ value: String?) -> Bool {
        guard let value,
              let components = URLComponents(string: value) else { return false }
        return components.host == GuaziPlaybackRequest.localHost
            && components.path == GuaziPlaybackRequest.localPath
    }

    /// 净化后的回环清单失效时，只能重建另一份净化清单。
    ///
    /// 旧实现把 `purifierFallbackURL` 当成普通播放保底地址，导致本地
    /// 净化代理偶发 404/网络重连后，播放器重新加载带广告的原始清单，
    /// 于是总时长从约 2:21:07 跳回 2:21:28。这里先复用缓存内容，
    /// 缓存不存在时再重新抓取并净化；两条路径都不会把原始地址交给播放器。
    private func recoverFromPurifiedPlaybackFailure() {
        guard let originalURL = purifierFallbackURL,
              let source = currentSource,
              purifiedPlaybackRecoveryTask == nil else {
            return
        }

        if purifiedPlaybackRecoveryAttempts >= maxPurifiedPlaybackRecoveryAttempts {
            purifierFallbackURL = nil
            guard !advancePlaybackRouteAfterFailure() else { return }
            cancelPlaybackStartupWatchdog()
            playUrl = nil
            isPlaying = false
            isResolvingPlaybackURL = false
            errorMessage = "净化播放清单无法恢复，请稍后重试或更换片源"
            return
        }

        purifiedPlaybackRecoveryAttempts += 1
        let attempt = purifiedPlaybackRecoveryAttempts
        let token = playableResolveToken
        let headers = activePlaybackHeaders ?? playbackHeaders(for: source, mediaURL: originalURL)
        let sourceKey = source.key
        isResolvingPlaybackURL = true
        cancelPlaybackStartupWatchdog()

        purifiedPlaybackRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let cached = await M3U8Purifier.shared.republishCached(urlString: originalURL)
            let prepared: M3U8Purifier.PreparedURL
            if let cached {
                prepared = cached
            } else {
                prepared = await M3U8Purifier.shared.prepare(
                    urlString: originalURL,
                    headers: headers,
                    sourceKey: sourceKey
                )
            }

            guard !Task.isCancelled,
                  self.playableResolveToken == token,
                  self.currentSource?.key == sourceKey,
                  self.purifierFallbackURL == originalURL else {
                self.purifiedPlaybackRecoveryTask = nil
                return
            }

            guard prepared.didPurify else {
                self.purifiedPlaybackRecoveryTask = nil
                self.isResolvingPlaybackURL = false
                if attempt < self.maxPurifiedPlaybackRecoveryAttempts {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    guard !Task.isCancelled else { return }
                    self.recoverFromPurifiedPlaybackFailure()
                } else {
                    self.purifierFallbackURL = nil
                    guard !self.advancePlaybackRouteAfterFailure() else { return }
                    self.playUrl = nil
                    self.isPlaying = false
                    self.errorMessage = "净化播放清单无法恢复，请稍后重试或更换片源"
                }
                return
            }

            self.purifiedPlaybackRecoveryTask = nil
            self.purifiedPlaybackRecoveryAttempts = 0
            self.purifierFallbackURL = originalURL
            self.playUrl = prepared.url
            self.isPlaying = true
            self.isResolvingPlaybackURL = false
            self.errorMessage = nil
            self.shouldRetryAfterNetworkRecovery = false
            self.armPlaybackStartupWatchdog(
                preparedURL: prepared.url,
                fallbackURL: originalURL,
                token: token
            )
        }
    }

    @discardableResult
    private func advancePlaybackRouteAfterFailure() -> Bool {
        guard let info = vodInfo else { return false }
        attemptedPlaybackFlags.insert(selectedFlag)
        let episodeCounts = info.playUrlMap.mapValues(\.count)
        guard let nextFlag = PlaybackRouteFailoverPolicy.nextFlag(
            currentFlag: selectedFlag,
            orderedFlags: info.playFlags,
            episodeCounts: episodeCounts,
            episodeIndex: selectedEpisodeIndex,
            attemptedFlags: attemptedPlaybackFlags
        ) else {
            return false
        }
        attemptedPlaybackFlags.insert(nextFlag)
        selectFlag(nextFlag, automaticFailover: true)
        return true
    }

    private func armPlaybackStartupWatchdog(
        preparedURL: String,
        fallbackURL: String?,
        token: UUID
    ) {
        cancelPlaybackStartupWatchdog()
        let startingProgress = max(currentPlaybackSeconds(), 0)
        playbackStartupPosition = startingProgress
        let timeout = PlaybackStartupFallbackPolicy.timeout
        playbackStartupWatchdogTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.playableResolveToken == token,
                  self.playUrl == preparedURL,
                  self.purifierFallbackURL == fallbackURL,
                  PlaybackStartupFallbackPolicy.shouldFallback(
                    elapsed: timeout,
                    startingProgress: startingProgress,
                    currentProgress: self.currentPlaybackSeconds()
                  ) else { return }
            self.recoverFromPlaybackFailure()
        }
    }

    private func cancelPlaybackStartupWatchdog() {
        playbackStartupWatchdogTask?.cancel()
        playbackStartupWatchdogTask = nil
    }

    /// 返回指定剧集的实际播放地址，供下载任务使用。
    /// 不改变当前播放集、线路或播放器状态；无法解析或地址无效时返回 nil。
    func resolvedPlayableURL(for index: Int) async -> String? {
        guard currentEpisodes.indices.contains(index) else { return nil }
        let normalized = normalizedEpisodeURL(currentEpisodes[index].url)
        guard let source = currentSource else { return SourceService.validPlayableURL(normalized) }
        guard !isDirectPlayableURL(normalized, for: source) else {
            return SourceService.validPlayableURL(normalized)
        }
        guard let resolved = try? await sourceService.resolvePlayableURL(sourceBean: source, url: normalized) else {
            return nil
        }
        return SourceService.validPlayableURL(resolved)
    }

    private func normalizedEpisodeURL(_ url: String) -> String {
        if currentSource?.key.caseInsensitiveCompare("guazi") == .orderedSame,
           GuaziService.PlayRequest(url: url) != nil {
            return url
        }
        if let source = currentSource,
           PlaybackLineSelectionPolicy.preservesPlayerPageReferer(
            sourceKey: source.key,
            sourceName: source.name,
            sourceAPI: source.api
           ) {
            return KktvsResponseNormalizer.normalizeMediaURLPreservingWrapper(url)
        }
        return KktvsResponseNormalizer.normalizeMediaURL(url)
    }

    private func isDirectPlayableURL(_ url: String, for source: SourceBean) -> Bool {
        if source.key.caseInsensitiveCompare("guazi") == .orderedSame,
           GuaziService.PlayRequest(url: url) != nil {
            return false
        }
        if PlaybackLineSelectionPolicy.preservesPlayerPageReferer(
            sourceKey: source.key,
            sourceName: source.name,
            sourceAPI: source.api
        ), KktvsResponseNormalizer.embeddedMediaURL(in: url) != nil {
            return false
        }
        return KktvsResponseNormalizer.directMediaURL(url) != nil
    }

    /// 重置清晰度解析与选择状态。
    private func resetQualityState() {
        qualityResolveTask?.cancel()
        qualityResolveTask = nil
        qualityBaseEpisodeURL = ""
        qualityOptions = []
        selectedQualityId = PlaybackQualityOption.autoIdentifier
        qualityResolveToken = UUID()
    }

    private func updateQualityOptions(for episodeURL: String, resetSelection: Bool) {
        guard let trimmedEpisodeURL = SourceService.validPlayableURL(episodeURL) else {
            resetQualityState()
            return
        }

        // 切换剧集时先取消旧任务，避免异步回写错位。
        qualityResolveTask?.cancel()
        qualityResolveTask = nil

        let autoOption = PlaybackQualityOption.auto(url: trimmedEpisodeURL)
        let previousSelected = selectedQualityId

        qualityBaseEpisodeURL = trimmedEpisodeURL
        if resetSelection {
            selectedQualityId = PlaybackQualityOption.autoIdentifier
        }

        qualityOptions = [autoOption]

        if let cached = qualityOptionCache[trimmedEpisodeURL] {
            // 缓存命中时直接复用，避免重复网络解析。
            qualityOptions = cached
            if resetSelection || !cached.contains(where: { $0.id == selectedQualityId }) {
                selectedQualityId = PlaybackQualityOption.autoIdentifier
            } else if previousSelected != selectedQualityId && cached.contains(where: { $0.id == previousSelected }) {
                selectedQualityId = previousSelected
            }
            return
        }

        let token = UUID()
        qualityResolveToken = token
        qualityResolveTask = Task { [trimmedEpisodeURL, resetSelection, previousSelected] in
            let resolved = await resolveQualityOptions(for: trimmedEpisodeURL)
            guard !Task.isCancelled else { return }
            guard qualityResolveToken == token, qualityBaseEpisodeURL == trimmedEpisodeURL else { return }
            guard !resolved.isEmpty else { return }

            qualityOptionCache[trimmedEpisodeURL] = resolved
            qualityOptions = resolved

            if resetSelection {
                selectedQualityId = PlaybackQualityOption.autoIdentifier
            } else if resolved.contains(where: { $0.id == selectedQualityId }) {
                // 当前选择仍有效，保持不变
            } else if resolved.contains(where: { $0.id == previousSelected }) {
                selectedQualityId = previousSelected
            } else {
                selectedQualityId = PlaybackQualityOption.autoIdentifier
            }
        }
    }

    /// 尝试从 HLS 主播放列表解析多清晰度选项。
    private func resolveQualityOptions(for episodeURL: String) async -> [PlaybackQualityOption] {
        if currentSource?.key.caseInsensitiveCompare("guazi") == .orderedSame,
           GuaziService.PlayRequest(url: episodeURL) != nil {
            return []
        }
        guard let url = URL(string: episodeURL), Self.looksLikeHLSURL(url) else { return [] }
        guard let response = try? await network.getStringResponse(from: episodeURL) else { return [] }
        return Self.parseMasterPlaylist(response.text, masterURL: response.finalURL)
    }

    /// HLS 变体流中间模型。
    private struct HLSVariant {
        let url: String
        let name: String?
        let height: Int?
        let bandwidth: Int?
    }

    /// 轻量判断 URL 是否可能是 HLS 播放列表。
    private static func looksLikeHLSURL(_ url: URL) -> Bool {
        let lowercased = url.absoluteString.lowercased()
        if lowercased.contains(".m3u8") { return true }
        let ext = url.pathExtension.lowercased()
        return ext == "m3u8" || ext == "m3u"
    }

    /// 解析 HLS 主播放列表并生成清晰度选项。
    /// 仅当解析出 2 个及以上有效变体时才返回（否则不显示清晰度切换）。
    private static func parseMasterPlaylist(_ content: String, masterURL: URL) -> [PlaybackQualityOption] {
        guard content.localizedCaseInsensitiveContains("#EXT-X-STREAM-INF") else { return [] }

        let lines = content.components(separatedBy: .newlines)
        var variants: [HLSVariant] = []
        var index = 0

        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("#EXT-X-STREAM-INF:") else {
                index += 1
                continue
            }

            let attributeString = String(line.dropFirst("#EXT-X-STREAM-INF:".count))
            let attributes = parseAttributeMap(attributeString)

            var uri: String?
            var nextIndex = index + 1
            while nextIndex < lines.count {
                let candidate = lines[nextIndex].trimmingCharacters(in: .whitespacesAndNewlines)
                if candidate.isEmpty {
                    nextIndex += 1
                    continue
                }
                if candidate.hasPrefix("#") {
                    nextIndex += 1
                    continue
                }
                uri = candidate
                break
            }

            if let uri, !uri.isEmpty {
                let resolvedURL = URL(string: uri, relativeTo: masterURL)?.absoluteURL.absoluteString ?? uri
                let name = attributes["NAME"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                let bandwidth = attributes["BANDWIDTH"].flatMap(Int.init)
                let height: Int?
                if let resolution = attributes["RESOLUTION"] {
                    let parts = resolution.split(separator: "x")
                    if parts.count == 2 {
                        height = Int(parts[1])
                    } else {
                        height = nil
                    }
                } else {
                    height = nil
                }

                variants.append(HLSVariant(
                    url: resolvedURL,
                    name: name?.isEmpty == true ? nil : name,
                    height: height,
                    bandwidth: bandwidth
                ))
            }

            index = nextIndex + 1
        }

        guard !variants.isEmpty else { return [] }

        var seenURLs = Set<String>()
        let deduped = variants.filter { variant in
            let inserted = seenURLs.insert(variant.url).inserted
            return inserted
        }

        let sorted = deduped.sorted { lhs, rhs in
            let lhsHeight = lhs.height ?? -1
            let rhsHeight = rhs.height ?? -1
            if lhsHeight != rhsHeight {
                return lhsHeight > rhsHeight
            }
            let lhsBandwidth = lhs.bandwidth ?? -1
            let rhsBandwidth = rhs.bandwidth ?? -1
            if lhsBandwidth != rhsBandwidth {
                return lhsBandwidth > rhsBandwidth
            }
            return lhs.url < rhs.url
        }

        let masterURLString = masterURL.absoluteString
        var displayNameCount: [String: Int] = [:]
        let options = sorted.enumerated().map { offset, variant -> PlaybackQualityOption in
            let baseName: String
            if let name = variant.name, !name.isEmpty {
                baseName = name
            } else if let height = variant.height {
                baseName = "\(height)p"
            } else if let bandwidth = variant.bandwidth, bandwidth > 0 {
                baseName = "\(bandwidth / 1000)K"
            } else {
                baseName = "清晰度\(offset + 1)"
            }

            let newCount = (displayNameCount[baseName] ?? 0) + 1
            displayNameCount[baseName] = newCount
            let finalName = newCount > 1 ? "\(baseName) \(newCount)" : baseName

            return PlaybackQualityOption(id: variant.url, name: finalName, url: variant.url)
        }.filter { !$0.url.isEmpty && $0.url != masterURLString }

        guard options.count >= 2 else { return [] }

        var merged = [PlaybackQualityOption.auto(url: masterURLString)]
        merged.append(contentsOf: options)
        return merged
    }

    /// 解析 `EXT-X-STREAM-INF` 的属性串为键值字典。
    private static func parseAttributeMap(_ raw: String) -> [String: String] {
        var result: [String: String] = [:]
        let pairs = splitAttributes(raw)
        for pair in pairs {
            let components = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard components.count == 2 else { continue }
            let key = String(components[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            var value = String(components[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value.removeFirst()
                value.removeLast()
            }
            if !key.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    /// 按逗号分隔属性，但保留引号内逗号。
    private static func splitAttributes(_ raw: String) -> [String] {
        var parts: [String] = []
        var buffer = ""
        var inQuotes = false

        for char in raw {
            if char == "\"" {
                inQuotes.toggle()
                buffer.append(char)
                continue
            }

            if char == "," && !inQuotes {
                let item = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !item.isEmpty {
                    parts.append(item)
                }
                buffer.removeAll(keepingCapacity: true)
                continue
            }

            buffer.append(char)
        }

        let tail = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            parts.append(tail)
        }
        return parts
    }
}
