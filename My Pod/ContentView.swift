import SwiftUI

struct ContentView: View {
    // Owned by `My_PodApp`, not by this view.
    //
    // `@State private var x = Thing()` evaluates `Thing()` on *every* init of
    // the view struct and discards all but the first — and SwiftUI re-inits a
    // view struct constantly. That was costing an `IPodController`, a
    // `PlaylistStore` reload and a full library scan per redraw, which pegged a
    // core on a large library. The App struct is built once, so the stores are
    // built once.
    let controller: IPodController
    let libraryStore: MusicLibraryStore
    let playlistStore: PlaylistStore
    let manualStore: ManualTransferStore
    let syncEngine: SyncEngine

    @State private var showSyncSheet = false
    @State private var showManualSheet = false
    @State private var showIdentifySheet = false

    // Computed, not stored: a stored `private` property would make the
    // memberwise init private too. Reading `.active` in `body` still registers
    // the observation.
    private var profileStore: DeviceProfileStore { .shared }

    // Driven by the app-menu command, which has no view of its own to present
    // from — `Commands` is built alongside the window, not inside it.
    @Bindable private var updateChecker = UpdateChecker.shared

    var body: some View {
        VStack(spacing: 0) {
            HeaderView(
                info: controller.deviceInfo,
                status: controller.status,
                capacityBytes: controller.effectiveCapacityBytes,
                hasNonStockDrive: controller.hasNonStockDrive,
                rockWheelNotice: controller.rockWheelNotice,
                profile: profileStore.active,
                onEject: { controller.eject() },
                onIdentify: { showIdentifySheet = true }
            )
            .fixedSize(horizontal: false, vertical: true)
            MainTabView(
                controller: controller,
                libraryStore: libraryStore,
                playlistStore: playlistStore,
                manualStore: manualStore
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            StorageBarView(
                breakdown: controller.storage,
                pending: isManual ? manualStore.pending : libraryStore.pending,
                canSync: canSync,
                syncTitle: "Sync",
                onSync: startSync
            )
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 880, minHeight: 600)
        // "New" means "not on the iPod", so the library store needs the
        // device's track list. Feed it here rather than handing the store a
        // reference to the controller — this stays a one-way push, and
        // `initial: true` covers an iPod that was already mounted at launch.
        .onChange(of: controller.snapshot, initial: true) { _, snapshot in
            libraryStore.applyDeviceSnapshot(snapshot)
            playlistStore.applyDeviceSnapshot(snapshot)
            Task { await manualStore.refresh(device: controller.device) }
        }
        // Which iPod is attached decides whose settings and selection are in
        // force. Two hops rather than one: the controller reports the device,
        // the profile store decides which profile that is, and the two stores
        // follow the profile. Nothing below needs to know about device identity.
        .onChange(of: controller.deviceInfo, initial: true) { _, info in
            profileStore.deviceChanged(info: info, capacityBytes: controller.effectiveCapacityBytes)
        }
        .onChange(of: profileStore.active, initial: true) { _, profile in
            libraryStore.activate(profile)
            playlistStore.activate(profile)
        }
        // Checking a playlist selects its tracks. Same one-way push as the
        // device snapshot above: the playlist store resolves its entries to
        // paths, the library store canonicalizes them against the scan.
        //
        // Three triggers, because three different things invalidate the set:
        // the user checking a playlist, a reload picking up edited .m3u files,
        // and a new library root changing what relative entries resolve to.
        .onChange(of: playlistStore.selectedNameKeys, initial: true) { _, _ in
            pushPlaylistSelection()
        }
        .onChange(of: playlistStore.playlists) { _, _ in
            pushPlaylistSelection()
        }
        .onChange(of: libraryStore.libraryRoot) { _, _ in
            pushPlaylistSelection()
        }
        .task {
            DockProgressTracker.shared.start(engine: syncEngine, store: libraryStore)
            // Converted files for quality settings no iPod is set to have no
            // consumer. Collecting at launch is what keeps a per-ceiling cache
            // bounded instead of accumulating one copy per setting ever tried.
            profileStore.collectUnusedCaches(libraryRoot: libraryStore.libraryRoot)
        }
        .sheet(isPresented: $showSyncSheet) {
            SyncSheetView(engine: syncEngine, controller: controller, onCommit: commitSync)
        }
        // Same shell as the sync sheet, deliberately: committing a change to
        // the iPod should look and feel identical whichever mode produced it.
        .sheet(isPresented: $showManualSheet) {
            ManualSheetView(store: manualStore, onCommit: commitManualAdd)
        }
        .sheet(isPresented: $showIdentifySheet) {
            IdentifySheet(controller: controller, capacityBytes: controller.effectiveCapacityBytes)
        }
        .sheet(isPresented: $updateChecker.isPresenting) {
            UpdateSheet(checker: updateChecker)
        }
    }

    private func pushPlaylistSelection() {
        libraryStore.applyPlaylistSelection(
            playlistStore.selectedTrackPaths(libraryRoot: libraryStore.libraryRoot)
        )
    }

    /// Playlists bound for the iPod. In `.entireLibrary` mode the per-playlist
    /// checkboxes are inert and everything goes, matching iTunes — where the
    /// same radio governed playlists and tracks together.
    private var playlistsToSync: [Playlist] {
        libraryStore.syncMode == .entireLibrary
            ? playlistStore.playlists
            : playlistStore.selectedPlaylists
    }

    private var isManual: Bool { profileStore.active.manageManually }

    /// The primary button does whatever "make this iPod match what I set up"
    /// means for the mode it's in: run the mirror, or commit the manual queue.
    /// One action, one place — the mode changes what it does, not where it is.
    private var canSync: Bool {
        guard controller.status == .ready else { return false }
        if isManual {
            return manualStore.hasPendingChanges && !manualStore.isBusy
        }
        return libraryStore.libraryRoot != nil
    }

    private func startSync() {
        if isManual {
            // Clear a previous run's outcome, or the sheet opens on the last
            // result rather than on what's queued now.
            manualStore.resetState()
            showManualSheet = true
            return
        }
        guard canSync,
              let root = libraryStore.libraryRoot,
              let device = controller.device else {
            Log.ui.warning("sync clicked but cannot sync (status=\(controller.status), root=\(libraryStore.libraryRoot != nil))")
            return
        }
        Log.ui.info("user clicked Sync")
        showSyncSheet = true
        Task {
            await syncEngine.plan(
                libraryRoot: root,
                library: libraryStore.library,
                selectedPaths: libraryStore.effectiveSelectedPaths,
                playlists: playlistsToSync,
                device: device,
                ceiling: libraryStore.ceiling,
                freeBytes: controller.storage.free
            )
        }
    }

    private func commitManualAdd() {
        guard let device = controller.device else { return }
        let free = controller.storage.free
        Log.ui.info("user confirmed manual changes")
        Task {
            await manualStore.commit(to: device, freeBytes: free, library: libraryStore.library)
            // Track count and free space both moved.
            controller.refresh()
        }
    }

    private func commitSync() {
        guard case let .planned(plan) = syncEngine.state,
              let root = libraryStore.libraryRoot,
              let device = controller.device else { return }
        Log.ui.info("user confirmed Sync")
        Task {
            await syncEngine.execute(
                plan: plan,
                libraryRoot: root,
                device: device
            )
            if case .finished(let outcome) = syncEngine.state,
               !outcome.cancelled, outcome.failed == 0, outcome.convertedFailures == 0,
               controller.device === device {
                controller.refresh(afterSuccessfulSync: true)
            } else {
                controller.refresh()
            }
        }
    }
}

#Preview {
    ContentView(
        controller: IPodController(),
        libraryStore: MusicLibraryStore(),
        playlistStore: PlaylistStore(),
        manualStore: ManualTransferStore(),
        syncEngine: SyncEngine()
    )
}
