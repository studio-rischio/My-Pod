import Foundation
import Observation

@MainActor
@Observable
final class SyncEngine {
    private(set) var state: SyncState = .idle

    /// The conversion settings of the iPod being synced. Set by `plan`, and
    /// reused by `execute` so a single run can't straddle a device swap.
    /// Starts at the default profile's ceiling purely so it's never nil.
    private(set) var conversionService = ConversionService(ceiling: .current)
    private var cancelRequested = false
    private var plannedPlaylists: [Playlist] = []
    private var plannedRoot: URL?
    private var plannedDevice: IPodDevice?

    /// Phase weighting for the run in flight, derived from its plan. Only the
    /// Dock bar uses it — the in-app sheet shows real per-phase counts.
    private(set) var phaseWeights: SyncPhaseWeights?

    /// Progress across the whole sync as a single 0–1 value, or nil when no
    /// sync is running. Feeds the Dock tile.
    var overallFraction: Double? {
        guard case .running(let progress) = state else { return nil }
        return phaseWeights?.fraction(at: progress)
    }

    /// Scratch dir for artwork files extracted from embedded sources.
    /// Lives in Caches so macOS can clean it; we wipe it at the start of each sync.
    private let artworkScratchDir: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("My Pod/sync-artwork", isDirectory: true)
    }()

    func reset() {
        state = .idle
        plannedRoot = nil
        plannedDevice = nil
        plannedPlaylists = []
        cancelRequested = false
        phaseWeights = nil
    }

    /// User-initiated cancel. The engine finishes the current track (so the iPod
    /// isn't left mid-write), then saves whatever progress was made.
    func cancel() {
        Log.sync.warning("cancel requested by user")
        cancelRequested = true
    }

    var isCancelling: Bool {
        guard cancelRequested else { return false }
        if case .running = state { return true }
        return false
    }

    // MARK: - Plan

    func plan(
        libraryRoot: URL,
        library: MusicLibrary,
        selectedPaths: Set<String>,
        playlists: [Playlist],
        device: IPodDevice,
        ceiling: ConversionCeiling,
        freeBytes: UInt64
    ) async {
        Log.sync.info("plan started: \(selectedPaths.count) selected, \(playlists.count) playlists, quality \(ceiling.rawValue)")
        state = .planning
        cancelRequested = false
        conversionService = ConversionService(ceiling: ceiling)

        // Backstop, not the mechanism. A manually managed iPod shows no Music
        // tab and no Sync button, so this should be unreachable — but the whole
        // point of the mode is that a mirror must never run against a device
        // that owns its own contents, and "unreachable" is a property of today's
        // UI rather than of the engine.
        guard !DeviceProfileStore.shared.active.manageManually else {
            Log.sync.error("refusing to plan: this iPod is managed by hand")
            state = .failed(
                "This iPod is set to be managed by hand, so it doesn't sync with your library. "
                + "Use the Manual tab to add or remove music, or switch it back in the General tab."
            )
            return
        }
        let iPodTracks = await device.tracks()
        let devicePlaylists = await device.userPlaylists()

        if let refusal = Self.refusalReason(library: library, iPodTrackCount: iPodTracks.count) {
            Log.sync.error("refusing to plan: library scanned 0 tracks while the iPod holds \(iPodTracks.count)")
            state = .failed(refusal)
            return
        }

        guard library.scanIssues.isEmpty else {
            state = .failed("The library scan skipped \(library.scanIssues.count) item(s). Make sure the files are readable and downloaded, then rescan before syncing.")
            return
        }
        let profile = DeviceProfileStore.shared.active
        let plan = await Self.computePlan(
            libraryRoot: libraryRoot,
            library: library,
            selectedPaths: selectedPaths,
            playlists: playlists,
            iPodTracks: iPodTracks,
            devicePlaylists: devicePlaylists,
            conversion: conversionService,
            freeBytes: freeBytes,
            artworkQueued: ArtworkSync.queued(for: profile),
            artworkSyncedAt: ArtworkSync.baseline(for: profile)
        )

        guard plan.fits else {
            let short = Self.byteString(plan.shortfallBytes)
            Log.sync.error("refusing to plan: needs \(short) more than the iPod has free")
            state = .failed(Self.capacityRefusal(plan))
            return
        }

        Log.sync.info("plan: +\(plan.toAddCount) -\(plan.toRemoveCount), \(plan.unchangedCount) unchanged, \(plan.pendingConversion.count) need convert, \(plan.artworkUpdates.count) artwork")
        Log.playlist.info("plan: playlists +\(plan.playlists(.added).count) -\(plan.playlists(.removed).count) ~\(plan.playlists(.modified).count), \(plan.playlists(.unchanged).count) unchanged")
        plannedRoot = libraryRoot
        plannedDevice = device
        plannedPlaylists = playlists
        state = .planned(plan)
    }

    /// Why a sync must not be planned, or nil to proceed.
    ///
    /// `LibraryScanner` fails soft: an unreadable root — an external drive that
    /// isn't mounted, a renamed folder — returns an empty library rather than an
    /// error, and is then indistinguishable from a real one. Because the desired
    /// set is `selected ∩ scanned` (see `computePlan`), an empty scan drops every
    /// track and the plan becomes "remove everything on the device".
    ///
    /// That plan is shown before it runs, so it isn't silent, but it is one
    /// confirmation away from erasing an iPod because a cable was loose. Wiping
    /// is the only mistake here that destroys something the user can't get back
    /// from this app, so it's refused rather than offered.
    ///
    /// Deliberately narrow. Unticking everything in a library that *did* scan
    /// still clears the device — that's an explicit instruction, and it leaves
    /// `totalTracks > 0`. The cost is that a genuinely empty library folder can
    /// no longer be used to empty an iPod, which is a fair trade for the
    /// failure it prevents.
    static func refusalReason(library: MusicLibrary, iPodTrackCount: Int) -> String? {
        guard library.totalTracks == 0, iPodTrackCount > 0 else { return nil }
        return """
            Your music library scanned as empty, but the iPod holds \(iPodTrackCount) \
            track\(iPodTrackCount == 1 ? "" : "s"). Syncing now would remove all of them.

            This usually means the library folder can't be read — an external drive \
            that isn't connected, or a folder that moved or was renamed. Check that \
            \(library.root.path) is available, then scan again.
            """
    }

    /// Why a sync won't fit, phrased the way iTunes phrased it — naming the
    /// shortfall, not just the fact. "It doesn't fit" leaves you guessing how
    /// much to uncheck.
    static func capacityRefusal(_ plan: SyncPlan) -> String {
        let freed = plan.removedBytes > 0
            ? " After removing \(byteString(plan.removedBytes)) it would have \(byteString(plan.freeBytesBefore &+ plan.removedBytes))."
            : ""
        return """
            This sync needs \(byteString(plan.shortfallBytes)) more space than the iPod has.

            It would add \(byteString(plan.addedBytes)) to a device with \(byteString(plan.freeBytesBefore)) free.\(freed)

            Uncheck some music and try again — the storage bar at the bottom of \
            the window shows what fits as you go.
            """
    }

    static func byteString(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
    }

    static func computePlan(
        libraryRoot: URL,
        library: MusicLibrary,
        selectedPaths: Set<String>,
        playlists: [Playlist],
        iPodTracks: [TrackInfo],
        devicePlaylists: [DevicePlaylist],
        conversion: ConversionService,
        freeBytes: UInt64 = 0,
        artworkQueued: Set<String> = [],
        artworkSyncedAt: Date? = nil
    ) async -> SyncPlan {
        // 1. path → LibraryTrack lookup. Keyed by `.path` to dodge URL
        // canonicalization differences between scan and persistence.
        var byPath: [String: LibraryTrack] = [:]
        byPath.reserveCapacity(library.totalTracks)
        for artist in library.artists {
            for album in artist.albums {
                for t in album.tracks { byPath[t.url.path] = t }
            }
        }

        // 2. Desired set = checkbox-selected only. Playlists are NOT force-
        // included — their entries get pruned to whatever ends up on the iPod
        // during the playlist-write phase. This matches the iTunes "sync only
        // checked songs" model: an unchecked track stays off the iPod even if
        // a playlist references it.
        let desiredPaths: Set<String> = selectedPaths.intersection(byPath.keys)

        // 3. Build planned tracks.
        var planned: [PlannedTrack] = []
        planned.reserveCapacity(desiredPaths.count)
        for path in desiredPaths {
            guard let lib = byPath[path] else { continue }
            let needsConversion = conversion.needsConversion(lib)
            planned.append(PlannedTrack(
                library: lib,
                sourceURL: needsConversion ? conversion.iPodPlayableURL(for: lib) : lib.url,
                needsConversion: needsConversion
            ))
        }
        // Sort planned by artist/album/track for predictable progress UX.
        planned.sort { lhs, rhs in
            if lhs.library.artist != rhs.library.artist {
                return lhs.library.artist.localizedCaseInsensitiveCompare(rhs.library.artist) == .orderedAscending
            }
            if lhs.library.album != rhs.library.album {
                return lhs.library.album.localizedCaseInsensitiveCompare(rhs.library.album) == .orderedAscending
            }
            return lhs.library.trackNumber < rhs.library.trackNumber
        }

        // 4. Diff against the iPod using the shared TrackKey identity.
        let plannedKeys = Set(planned.map { TrackKey(plan: $0) })
        let playlistKeysByPath = Dictionary(
            planned.map { ($0.library.url.standardizedFileURL.path.precomposedStringWithCanonicalMapping, TrackKey(plan: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        let iPodByKey: [TrackKey: TrackInfo] = Dictionary(
            iPodTracks.map { (TrackKey(ipod: $0), $0) },
            uniquingKeysWith: { a, _ in a }
        )

        let toAdd = planned.filter { !iPodByKey.keys.contains(TrackKey(plan: $0)) }
        let toRemove = iPodTracks.filter { !plannedKeys.contains(TrackKey(ipod: $0)) }
        let unchangedCount = plannedKeys.count - toAdd.count

        // 5. Conversions still needed.
        let pendingConversion = planned
            .filter { $0.needsConversion && !conversion.isCached($0.library) }
            .map(\.library)

        // 6. Sizes.
        // `estimatedIPodBytes`, not `sizeBytes`: the source is what's on disk,
        // and for anything transcoded that's 2–3× what actually lands on the
        // device. Removals are already right — `TrackInfo.sizeBytes` is the
        // iPod's own record of the file it holds.
        let addedBytes: UInt64 = toAdd.reduce(0) { $0 &+ conversion.estimatedIPodBytes(for: $1.library) }
        let removedBytes: UInt64 = toRemove.reduce(0) { $0 &+ UInt64($1.sizeBytes) }

        // 7. Playlist diff. The post-sync device holds exactly `plannedKeys`,
        // so that's what playlist entries get resolved against.
        let playlistChanges = computePlaylistChanges(
            playlists: playlists,
            devicePlaylists: devicePlaylists,
            iPodTracks: iPodTracks,
            postSyncKeys: plannedKeys,
            libraryRoot: libraryRoot,
            keysByPath: playlistKeysByPath
        )

        // 8. Cover art that changed after this device last received it.
        // Restricted to `iPodTracks` — an album in `toAdd` gets its artwork
        // attached during the add, and re-pushing it afterwards would be a
        // second write of the same bytes.
        let artworkUpdates = ArtworkSync.updates(
            library: library,
            deviceTracks: iPodTracks,
            queued: artworkQueued,
            changedSince: artworkSyncedAt
        )

        // Fill missing genres only where the shared identity matches exactly
        // one source and one device track.
        var genreUpdates: [UInt32: String] = [:]
        let deviceTracksByKey = Dictionary(grouping: iPodTracks) { TrackKey(ipod: $0) }
        let sourcesByKey = Dictionary(grouping: byPath.values) { TrackKey(library: $0) }
        for source in planned {
            let key = TrackKey(plan: source)
            guard sourcesByKey[key]?.count == 1,
                  let matches = deviceTracksByKey[key], matches.count == 1,
                  let track = matches.first,
                  track.genre.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let genre = await AudioMetadataReader.genre(source.library.url) else { continue }
            genreUpdates[track.id] = genre
        }

        return SyncPlan(
            toAdd: toAdd,
            toRemove: toRemove,
            unchangedCount: unchangedCount,
            pendingConversion: pendingConversion,
            addedBytes: addedBytes,
            removedBytes: removedBytes,
            freeBytesBefore: freeBytes,
            playlistCount: playlists.count,
            playlistKeysByPath: playlistKeysByPath,
            playlistChanges: playlistChanges,
            artworkUpdates: artworkUpdates,
            genreUpdates: genreUpdates
        )
    }

    /// Diff the M3U playlists against the iPod's user playlists.
    ///
    /// Entries are resolved to `TrackKey`s and filtered to `postSyncKeys` —
    /// the playlist-write phase drops entries whose track isn't on the device,
    /// so a playlist "changes" when a track it references is being added or
    /// removed by this same sync, not only when the .m3u itself was edited.
    static func computePlaylistChanges(
        playlists: [Playlist],
        devicePlaylists: [DevicePlaylist],
        iPodTracks: [TrackInfo],
        postSyncKeys: Set<TrackKey>,
        libraryRoot: URL,
        keysByPath: [String: TrackKey]
    ) -> [PlaylistChange] {
        var keysByTrackID: [UInt32: TrackKey] = [:]
        keysByTrackID.reserveCapacity(iPodTracks.count)
        for t in iPodTracks { keysByTrackID[t.id] = TrackKey(ipod: t) }

        var deviceByName: [String: DevicePlaylist] = [:]
        for pl in devicePlaylists {
            deviceByName[Playlist.nameKey(pl.name)] = pl
        }

        var changes: [PlaylistChange] = []
        var seenNames = Set<String>()

        for playlist in playlists {
            let nameKey = playlist.nameKey
            seenNames.insert(nameKey)

            var resolved: [TrackKey] = []
            var unresolved = 0
            for entry in playlist.entries {
                guard let key = playlistEntryKey(entry: entry, libraryRoot: libraryRoot, keysByPath: keysByPath), postSyncKeys.contains(key) else {
                    unresolved += 1
                    continue
                }
                resolved.append(key)
            }
            let newKeys = Set(resolved)

            guard let existing = deviceByName[nameKey] else {
                changes.append(PlaylistChange(
                    name: playlist.name,
                    kind: .added,
                    entriesAdded: resolved.count,
                    entriesRemoved: 0,
                    finalCount: resolved.count,
                    unresolvedCount: unresolved
                ))
                continue
            }

            let oldOrder = existing.trackIDs.compactMap { keysByTrackID[$0] }
            let oldKeys = Set(oldOrder)
            let gained = newKeys.subtracting(oldKeys).count
            let lost = oldKeys.subtracting(newKeys).count
            changes.append(PlaylistChange(
                name: playlist.name,
                kind: oldOrder == resolved ? .unchanged : .modified,
                entriesAdded: gained,
                entriesRemoved: lost,
                finalCount: resolved.count,
                unresolvedCount: unresolved
            ))
        }

        // Anything left on the iPod without an .m3u backing it is going away.
        for pl in devicePlaylists where !seenNames.contains(Playlist.nameKey(pl.name)) {
            changes.append(PlaylistChange(
                name: pl.name,
                kind: .removed,
                entriesAdded: 0,
                entriesRemoved: pl.trackCount,
                finalCount: 0,
                unresolvedCount: 0
            ))
        }

        let order = Dictionary(uniqueKeysWithValues: PlaylistChange.Kind.allCases.enumerated().map { ($1, $0) })
        changes.sort { lhs, rhs in
            let l = order[lhs.kind] ?? 0, r = order[rhs.kind] ?? 0
            if l != r { return l < r }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        return changes
    }

    // MARK: - Execute

    func execute(
        plan: SyncPlan,
        libraryRoot: URL,
        device: IPodDevice
    ) async {
        guard plannedRoot == libraryRoot, plannedDevice === device else {
            state = .failed("The library folder or iPod changed. Review a new sync plan.")
            return
        }
        if !plan.hasWork, RockWheelGenreImport.supports(device.mountpoint) {
            state = .finished(SyncOutcome(
                added: 0, removed: 0, skipped: plan.unchangedCount, failed: 0,
                convertedFailures: 0, totalOnDevice: await device.trackCount(), cancelled: false
            ))
            return
        }
        do {
            try await device.checkDatabaseWrite()
        } catch {
            state = .failed(error.localizedDescription)
            return
        }

        let playlists = plannedPlaylists
        Log.sync.info("execute started: +\(plan.toAddCount) -\(plan.toRemoveCount) convert=\(plan.pendingConversion.count)")
        cancelRequested = false
        // Ask once, up front. Every artwork count below is reported against
        // this: when libgpod won't write covers, handing it one is not the same
        // as attaching one, and reporting otherwise is what sent #3 and #4
        // looking in the wrong place for hours.
        let artworkSupported = await device.deviceInfo()?.supportsArtwork ?? false
        phaseWeights = SyncPhaseWeights(plan: plan)
        var convertedFailures = 0
        var added = 0, removed = 0, addFailed = 0, removeFailed = 0

        // 1. Convert any pending tracks. Conversion runs to completion (mid-batch
        // cancel isn't supported yet) — but we honour cancel between phases.
        if !plan.pendingConversion.isEmpty {
            Log.sync.info("phase: converting (\(plan.pendingConversion.count) tracks)")
            let convertStart = Date()
            state = .running(SyncProgress(phase: .converting, completed: 0, total: plan.pendingConversion.count, phaseStartedAt: convertStart))
            let results = await conversionService.ensure(tracks: plan.pendingConversion) { [weak self] c, t in
                Task { @MainActor [weak self] in
                    if case .running(var p) = self?.state, p.phase == .converting {
                        p.completed = c
                        p.total = t
                        self?.state = .running(p)
                    }
                }
            }
            for (_, outcome) in results {
                if case .failure = outcome { convertedFailures += 1 }
            }
            Log.sync.info("phase: converting done (\(convertedFailures) failed of \(plan.pendingConversion.count))")
            if convertedFailures == plan.pendingConversion.count, !plan.pendingConversion.isEmpty {
                Log.sync.error("aborting: all \(convertedFailures) conversions failed")
                state = .failed("All \(convertedFailures) conversions failed.")
                return
            }
        }

        if cancelRequested {
            await finishCancelled(device: device, added: added, removed: removed,
                                  failed: addFailed + removeFailed,
                                  convertedFailures: convertedFailures)
            return
        }

        // 2. Remove tracks (per-track, with progress + cancel between each).
        if !plan.toRemove.isEmpty {
            Log.sync.info("phase: removing (\(plan.toRemove.count) tracks)")
            let removeStart = Date()
            state = .running(SyncProgress(phase: .removing, completed: 0, total: plan.toRemove.count, phaseStartedAt: removeStart))
            for (i, track) in plan.toRemove.enumerated() {
                if cancelRequested { break }
                state = .running(SyncProgress(
                    phase: .removing,
                    completed: i,
                    total: plan.toRemove.count,
                    detail: "\(track.artist) — \(track.title)",
                    phaseStartedAt: removeStart
                ))
                do {
                    try await device.removeTrack(trackID: track.id)
                    removed += 1
                } catch {
                    Log.sync.warning("remove failed: \(track.artist) — \(track.title): \(error.localizedDescription)")
                    removeFailed += 1
                }
            }
            state = .running(SyncProgress(phase: .removing, completed: removed + removeFailed, total: plan.toRemove.count, phaseStartedAt: removeStart))
            Log.sync.info("phase: removing done (\(removed) ok, \(removeFailed) failed)")
        }

        if cancelRequested {
            await finishCancelled(device: device, added: added, removed: removed,
                                  failed: addFailed + removeFailed,
                                  convertedFailures: convertedFailures)
            return
        }

        // 3. Add tracks.
        let validToAdd = plan.toAdd.filter {
            FileManager.default.fileExists(atPath: $0.sourceURL.path)
        }
        let missingFromDisk = plan.toAdd.count - validToAdd.count
        addFailed += missingFromDisk
        if missingFromDisk > 0 {
            Log.sync.warning("\(missingFromDisk) planned tracks missing from disk before add phase")
        }

        if !validToAdd.isEmpty {
            Log.sync.info("phase: adding (\(validToAdd.count) tracks)")
            let addStart = Date()
            state = .running(SyncProgress(phase: .adding, completed: 0, total: validToAdd.count, phaseStartedAt: addStart))

            // Artwork scratch dir for embedded-art fallback. Wiped at the
            // start of each sync so stale extracted images don't accumulate.
            // Files in here must outlive itdb_write — libgpod stores the path
            // in track->artwork and renders the bytes lazily during save.
            try? FileManager.default.removeItem(at: artworkScratchDir)
            try? FileManager.default.createDirectory(at: artworkScratchDir, withIntermediateDirectories: true)
            let locator = ArtworkLocator(scratchDir: artworkScratchDir)

            var artworkFound = 0
            var artworkMissing = 0

            for (i, planned) in validToAdd.enumerated() {
                if cancelRequested { break }
                state = .running(SyncProgress(
                    phase: .adding,
                    completed: i,
                    total: validToAdd.count,
                    detail: "\(planned.library.artist) — \(planned.library.title)",
                    phaseStartedAt: addStart
                ))
                let props = await AudioMetadataReader.read(planned.sourceURL)
                // Resolve cover art per-track; ArtworkLocator caches by album
                // dir so each album's lookup runs once. The cover URL is
                // passed straight through to ipod_add_track_full so artwork
                // is wired up in the same atomic call as the track add — same
                // order as ipod-sync.c.
                let albumDir = planned.library.url.deletingLastPathComponent()
                let coverURL = await locator.locate(
                    albumDir: albumDir,
                    candidateAudioFile: planned.sourceURL
                )
                if coverURL == nil {
                    artworkMissing += 1
                    Log.artwork.debug("no cover for \(planned.library.artist) / \(planned.library.album)")
                }
                do {
                    try await device.addTrack(
                        filepath: planned.sourceURL,
                        title: planned.library.title,
                        artist: planned.library.artist,
                        album: planned.library.album,
                        trackNumber: planned.library.trackNumber,
                        durationMS: props.durationMS,
                        bitrate: props.bitrate,
                        sampleRate: props.sampleRate,
                        filetype: props.filetypeString,
                        genre: await AudioMetadataReader.genre(planned.library.url),
                        artworkPath: coverURL?.path
                    )
                    added += 1
                    if coverURL != nil { artworkFound += 1 }
                } catch {
                    Log.sync.warning("add failed: \(planned.library.artist) — \(planned.library.title): \(error.localizedDescription)")
                    addFailed += 1
                }
            }
            state = .running(SyncProgress(phase: .adding, completed: added, total: validToAdd.count, phaseStartedAt: addStart))
            if artworkSupported {
                Log.sync.info("phase: adding done (\(added) ok, \(addFailed) failed) — artwork: \(artworkFound) attached, \(artworkMissing) missing")
            } else {
                Log.sync.info("phase: adding done (\(added) ok, \(addFailed) failed) — artwork: 0 written (\(artworkFound) cover(s) found but this iPod isn't identified, so libgpod writes none)")
                Log.artwork.error("\(artworkFound) cover(s) were found and passed to libgpod, and none reached the iPod. Identify the iPod to fix this.")
            }
        }

        if cancelRequested {
            await finishCancelled(device: device, added: added, removed: removed,
                                  failed: addFailed + removeFailed,
                                  convertedFailures: convertedFailures)
            return
        }

        // 4. Cover art for albums the iPod already holds.
        //
        // Nothing is copied — `setTrackArtwork` is a database edit, and libgpod
        // renders the thumbnails during save — so this is cheap even when the
        // whole library qualifies. It runs after the add phase because tracks in
        // `toAdd` got their artwork attached during the add itself.
        var artworkUpdated = 0
        if !plan.artworkUpdates.isEmpty {
            Log.artwork.info("phase: artwork (\(plan.artworkUpdates.count) albums)")
            let artworkStart = Date()
            for (i, update) in plan.artworkUpdates.enumerated() {
                if cancelRequested { break }
                state = .running(SyncProgress(
                    phase: .artwork,
                    completed: i,
                    total: plan.artworkUpdates.count,
                    detail: "\(update.artist) — \(update.album)",
                    phaseStartedAt: artworkStart
                ))
                if await ArtworkSync.apply(update, to: device) { artworkUpdated += 1 }
            }
            state = .running(SyncProgress(
                phase: .artwork,
                completed: plan.artworkUpdates.count,
                total: plan.artworkUpdates.count,
                phaseStartedAt: artworkStart
            ))
            if artworkSupported {
                Log.artwork.info("phase: artwork done (\(artworkUpdated) of \(plan.artworkUpdates.count) albums)")
            } else {
                Log.artwork.error("phase: artwork done — 0 of \(plan.artworkUpdates.count) albums reached the iPod; it isn't identified, so libgpod writes no cover art")
            }
        }

        if cancelRequested {
            await finishCancelled(device: device, added: added, removed: removed,
                                  failed: addFailed + removeFailed,
                                  convertedFailures: convertedFailures)
            return
        }

        // 5. Playlists — wipe iPod's user playlists and rewrite from M3Us.
        let playlistOutcome = await syncPlaylists(
            playlists: playlists,
            changes: plan.playlistChanges,
            libraryRoot: libraryRoot,
            keysByPath: plan.playlistKeysByPath,
            device: device
        )

        if cancelRequested {
            await finishCancelled(device: device, added: added, removed: removed,
                                  failed: addFailed + removeFailed,
                                  convertedFailures: convertedFailures,
                                  playlists: playlistOutcome)
            return
        }

        // 6. Save.
        Log.sync.info("phase: saving (writing iTunesDB + rendering thumbnails)")
        state = .running(SyncProgress(phase: .saving, completed: 0, total: 1))
        let genresUpdated = await device.fillMissingGenres(plan.genreUpdates)
        do {
            try await device.save()
        } catch {
            Log.sync.error("save failed: \(error.localizedDescription)")
            state = .failed(error.localizedDescription)
            return
        }

        // Baseline moves only here — after a save that landed. A run that
        // failed or was cancelled leaves it alone, so the same artwork is still
        // pending next time rather than being quietly written off.
        let syncedProfile = DeviceProfileStore.shared.active
        ArtworkSync.markSynced(syncedProfile)
        ArtworkSync.clearQueue(for: syncedProfile)

        let totalOnDevice = await device.trackCount()
        Log.sync.info("sync finished: added=\(added) removed=\(removed) skipped=\(plan.unchangedCount) failed=\(addFailed + removeFailed) totalOnDevice=\(totalOnDevice) playlists +\(playlistOutcome.added)/-\(playlistOutcome.removed)/~\(playlistOutcome.updated)")
        state = .finished(SyncOutcome(
            added: added,
            removed: removed,
            skipped: plan.unchangedCount,
            failed: addFailed + removeFailed,
            convertedFailures: convertedFailures,
            totalOnDevice: totalOnDevice,
            cancelled: false,
            playlistsAdded: playlistOutcome.added,
            playlistsRemoved: playlistOutcome.removed,
            playlistsUpdated: playlistOutcome.updated,
            artworkUpdated: artworkUpdated,
            genresUpdated: genresUpdated
        ))
    }

    /// Save whatever was accomplished and emit a `.finished(cancelled: true)` outcome.
    private func finishCancelled(
        device: IPodDevice,
        added: Int,
        removed: Int,
        failed: Int,
        convertedFailures: Int,
        playlists: PlaylistSyncOutcome = PlaylistSyncOutcome()
    ) async {
        Log.sync.info("finishing cancelled sync: saving partial progress")
        state = .running(SyncProgress(phase: .saving, completed: 0, total: 1))
        try? await device.save()
        let totalOnDevice = await device.trackCount()
        Log.sync.info("sync cancelled: added=\(added) removed=\(removed) failed=\(failed) totalOnDevice=\(totalOnDevice)")
        state = .finished(SyncOutcome(
            added: added,
            removed: removed,
            skipped: 0,
            failed: failed,
            convertedFailures: convertedFailures,
            totalOnDevice: totalOnDevice,
            cancelled: true,
            playlistsAdded: playlists.added,
            playlistsRemoved: playlists.removed,
            playlistsUpdated: playlists.updated
        ))
    }

    /// Tally of what the playlist phase actually did, for the finished summary.
    /// `nonisolated` so `finishCancelled` can default-construct one — default
    /// argument expressions are evaluated outside the actor.
    private nonisolated struct PlaylistSyncOutcome {
        var added = 0
        var removed = 0
        var updated = 0
    }

    /// Replace the iPod's user playlists with the contents of the M3U store.
    /// Each playlist is created fresh, then populated by matching every entry
    /// against the iPod's tracks via (artist, album, title) keys parsed out
    /// of the entry's relative path.
    ///
    /// `changes` is the plan's playlist diff — used only for the progress
    /// detail line and the finished tally. Every playlist is rewritten
    /// regardless of what it says.
    private func syncPlaylists(
        playlists: [Playlist],
        changes: [PlaylistChange],
        libraryRoot: URL,
        keysByPath: [String: TrackKey],
        device: IPodDevice
    ) async -> PlaylistSyncOutcome {
        let total = playlists.count
        Log.sync.info("phase: playlists (\(total) playlists)")
        let plStart = Date()
        state = .running(SyncProgress(phase: .playlists, completed: 0, total: max(total, 1), phaseStartedAt: plStart))

        var changeByName: [String: PlaylistChange] = [:]
        for change in changes { changeByName[change.name] = change }
        var outcome = PlaylistSyncOutcome()

        // Always purge: keeps iPod state in sync with the M3U directory.
        let cleared = await device.clearUserPlaylists()
        Log.sync.debug("cleared \(cleared) existing user playlists from iPod")
        // Playlists with no .m3u backing them are gone as of the purge above —
        // nothing recreates them, so they count as removed right here.
        outcome.removed = changes.filter { $0.kind == .removed }.count

        guard total > 0 else {
            state = .running(SyncProgress(phase: .playlists, completed: 0, total: 1, phaseStartedAt: plStart))
            return outcome
        }

        // Keyed to a track's *position*, not its ID. libgpod assigns IDs in
        // `itdb_write`, so every track added earlier in this same sync still
        // reports id 0 — and looking one up by ID returns whichever track is
        // first with that value, collapsing an entire playlist onto one song.
        // It only ever worked for tracks already on the device before the sync,
        // which is why it survived: the failure is invisible on every run except
        // the first.
        //
        // Nothing between here and the adds below may alter `itdb->tracks`.
        // Clearing playlists and creating them doesn't, which is what makes the
        // index safe to hold across this loop.
        let iPodTracks = await device.tracks()
        var indexByKey: [TrackKey: Int] = [:]
        for (index, t) in iPodTracks.enumerated() { indexByKey[TrackKey(ipod: t)] = index }

        for (i, playlist) in playlists.enumerated() {
            if cancelRequested { break }
            let change = changeByName[playlist.name]
            state = .running(SyncProgress(
                phase: .playlists,
                completed: i,
                total: total,
                detail: Self.playlistDetail(name: playlist.name, change: change),
                phaseStartedAt: plStart
            ))
            do {
                let playlistID = try await device.createPlaylist(name: playlist.name)
                var matched = 0
                var unmatched = 0
                var distinct: Set<Int> = []
                for entry in playlist.entries {
                    guard let key = Self.playlistEntryKey(entry: entry, libraryRoot: libraryRoot, keysByPath: keysByPath) else {
                        unmatched += 1
                        continue
                    }
                    guard let index = indexByKey[key] else {
                        unmatched += 1
                        continue
                    }
                    try? await device.addTrackToPlaylist(playlistID: playlistID, trackIndex: index)
                    distinct.insert(index)
                    matched += 1
                }
                // A playlist collapsing onto a handful of tracks is not something
                // a user builds; it's this class of bug. Cheap to check, and the
                // absence of it is what turned the ID version into an afternoon
                // of forensics instead of one line in the log.
                if matched > 1, distinct.count * 2 < matched {
                    Log.playlist.error(
                        "playlist \"\(playlist.name)\": \(matched) entries resolved to only \(distinct.count) distinct track(s) — this is a bug, not a playlist"
                    )
                }
                switch change?.kind {
                case .added: outcome.added += 1
                case .modified: outcome.updated += 1
                default: break
                }
                Log.sync.info("playlist \"\(playlist.name)\": \(matched) matched, \(unmatched) skipped (not on iPod)")
            } catch {
                Log.sync.warning("playlist \"\(playlist.name)\" failed: \(error.localizedDescription)")
                continue
            }
        }
        state = .running(SyncProgress(phase: .playlists, completed: total, total: total, phaseStartedAt: plStart))
        return outcome
    }

    /// Progress line for one playlist: the name plus what's happening to it,
    /// so the phase doesn't read as "rewriting everything" when only one
    /// playlist actually changed.
    private static func playlistDetail(name: String, change: PlaylistChange?) -> String {
        guard let change else { return name }
        switch change.kind {
        case .added:
            return "Adding \"\(name)\" (\(change.finalCount) tracks)"
        case .modified:
            var parts: [String] = []
            if change.entriesAdded > 0 { parts.append("+\(change.entriesAdded)") }
            if change.entriesRemoved > 0 { parts.append("−\(change.entriesRemoved)") }
            return "Updating \"\(name)\" (\(parts.joined(separator: " ")))"
        case .removed:
            return "Removing \"\(name)\""
        case .unchanged:
            return "\"\(name)\" (unchanged)"
        }
    }

    /// Resolve the path in an M3U entry to the scanned track. Parsing the album
    /// from that path would disagree with an embedded album title such as
    /// "The King of Limbs" inside a "2011 - The King of Limbs" folder.
    private static func playlistEntryKey(
        entry: PlaylistEntry,
        libraryRoot: URL,
        keysByPath: [String: TrackKey]
    ) -> TrackKey? {
        let path = entry.resolvedURL(libraryRoot: libraryRoot).standardizedFileURL.path
        if let key = keysByPath[path.precomposedStringWithCanonicalMapping] { return key }
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return keysByPath[String(cString: resolved).precomposedStringWithCanonicalMapping]
    }

}
