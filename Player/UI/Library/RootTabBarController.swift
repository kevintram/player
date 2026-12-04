import UIKit

final class RootTabBarController: UITabBarController {
    private let environment: AppEnvironment
    let libraryViewController: LibraryViewController
    let collectionsViewController: CollectionsViewController
    let searchViewController: SearchViewController
    private var libraryTab: UITab!
    private var collectionsTab: UITab!
    private var searchTab: UISearchTab!
    private let miniPlayerView = MiniPlayerAccessoryView()
    private var isMiniPlayerVisible = false
    private var visibilityAnimationGeneration = 0
    private weak var presentedPlayer: PlayerViewController?
    private var reusablePlayer: PlayerViewController?
    private var activePiPPlayer: PlayerViewController?

    override var selectedTab: UITab? {
        didSet {
            if isViewLoaded {
                updateMiniPlayerVisibility()
            }
        }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        self.libraryViewController = LibraryViewController(environment: environment)
        self.collectionsViewController = CollectionsViewController()
        self.searchViewController = SearchViewController(environment: environment)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.background
        view.tintColor = ThemeColors.primaryInk

        delegate = self
        wireCallbacks()

        let libraryNav = UINavigationController(rootViewController: libraryViewController)
        let collectionsNav = UINavigationController(rootViewController: collectionsViewController)
        let searchNav = UINavigationController(rootViewController: searchViewController)

        let libTab = UITab(
            title: "Library",
            image: UIImage(systemName: "square.stack"),
            identifier: "library"
        ) { _ in libraryNav }
        self.libraryTab = libTab

        let collTab = UITab(
            title: "Collections",
            image: UIImage(systemName: "square.grid.2x2"),
            identifier: "collections"
        ) { _ in collectionsNav }
        self.collectionsTab = collTab

        let searchTab = UISearchTab { _ in searchNav }
        searchTab.automaticallyActivatesSearch = true
        self.searchTab = searchTab

        tabBarMinimizeBehavior = .never
        tabs = [libTab, collTab, searchTab]
        setupMiniPlayer()
        selectedTab = libTab

        Task { @MainActor [weak self] in
            guard let self else { return }
            async let libraryLoad: Void = self.environment.libraryStore.reload()
            async let queueLoad: Void = self.environment.queueStore.reload()
            _ = await (libraryLoad, queueLoad)
            self.environment.playbackController.restoreLastPlayedItem(from: self.environment.libraryStore.items)
        }
    }

    override func updateProperties() {
        super.updateProperties()
        let playback = environment.playbackController
        let item = playback.currentItem
        let isPlaying = playback.isPlaying

        if let item {
            miniPlayerView.configure(item: item, isPlaying: isPlaying, loader: environment.artworkLoader)
            if !item.isVideo {
                activePiPPlayer?.stopPictureInPictureIfNeeded()
            }
        } else {
            activePiPPlayer?.stopPictureInPictureIfNeeded()
        }
        updateMiniPlayerVisibility()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let miniIndex = view.subviews.firstIndex(of: miniPlayerView),
           let tabIndex = view.subviews.firstIndex(of: tabBar),
           miniIndex != tabIndex - 1 {
            view.insertSubview(miniPlayerView, belowSubview: tabBar)
        }
        updateChildBottomInsets()
    }

    private func setupMiniPlayer() {
        miniPlayerView.translatesAutoresizingMaskIntoConstraints = false
        miniPlayerView.alpha = 0
        miniPlayerView.isHidden = true
        miniPlayerView.isUserInteractionEnabled = false
        if tabBar.superview === view {
            view.insertSubview(miniPlayerView, belowSubview: tabBar)
        } else {
            view.addSubview(miniPlayerView)
        }

        NSLayoutConstraint.activate([
            miniPlayerView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            miniPlayerView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            miniPlayerView.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: -8)
        ])
    }

    private func updateChildBottomInsets() {
        let hasItem = environment.playbackController.currentItem != nil
        let measuredHeight = miniPlayerView.bounds.height > 0 ? miniPlayerView.bounds.height : 52
        let bottomExtra: CGFloat = hasItem ? ceil(measuredHeight) + 16 : 0
        if libraryViewController.additionalSafeAreaInsets.bottom != bottomExtra {
            libraryViewController.additionalSafeAreaInsets.bottom = bottomExtra
        }
        if collectionsViewController.additionalSafeAreaInsets.bottom != bottomExtra {
            collectionsViewController.additionalSafeAreaInsets.bottom = bottomExtra
        }
    }

    private func updateMiniPlayerVisibility() {
        updateChildBottomInsets()

        let hasItem = environment.playbackController.currentItem != nil
        let shouldShow = hasItem && selectedTab !== searchTab
        guard shouldShow != isMiniPlayerVisible else { return }
        isMiniPlayerVisible = shouldShow
        visibilityAnimationGeneration &+= 1
        let generation = visibilityAnimationGeneration

        let animated = view.window != nil
        if shouldShow {
            miniPlayerView.isHidden = false
            miniPlayerView.isUserInteractionEnabled = true
            if animated {
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]
                ) {
                    self.miniPlayerView.alpha = 1
                }
            } else {
                miniPlayerView.alpha = 1
            }
        } else {
            miniPlayerView.isUserInteractionEnabled = false
            if animated {
                UIView.animate(
                    withDuration: 0.16,
                    delay: 0,
                    options: [.beginFromCurrentState, .curveEaseIn]
                ) {
                    self.miniPlayerView.alpha = 0
                } completion: { _ in
                    if self.visibilityAnimationGeneration == generation && !self.isMiniPlayerVisible {
                        self.miniPlayerView.isHidden = true
                    }
                }
            } else {
                miniPlayerView.alpha = 0
                miniPlayerView.isHidden = true
            }
        }
    }

    private func wireCallbacks() {
        let openAndPlay: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            if self.environment.playbackController.currentItem?.id != item.id {
                self.environment.playbackController.loadAndPlay(item)
            } else if !self.environment.playbackController.isPlaying {
                self.environment.playbackController.play()
            }
            self.presentPlayer()
        }

        let playNext: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.queueStore.playNext(itemID: item.id)
                self.showToast("Playing Next")
            }
        }

        let playLast: (MediaItemRecord) -> Void = { [weak self] item in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.queueStore.playLast(itemID: item.id)
                self.showToast("Added to Up Next")
            }
        }

        libraryViewController.onSelectItem = openAndPlay
        libraryViewController.onPlayNext = playNext
        libraryViewController.onPlayLast = playLast

        searchViewController.onSelectItem = openAndPlay
        searchViewController.onPlayNext = playNext
        searchViewController.onPlayLast = playLast

        miniPlayerView.onTapOpenPlayer = { [weak self] in
            self?.presentPlayer()
        }
        miniPlayerView.onTogglePlayPause = { [weak self] in
            self?.environment.playbackController.togglePlayPause()
        }
    }

    func presentPlayer() {
        guard environment.playbackController.currentItem != nil else { return }
        // A tap while the player is still closing would otherwise be dropped.
        if let closing = presentedViewController, closing.isBeingDismissed,
           let coordinator = closing.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] context in
                guard !context.isCancelled else { return }
                self?.presentPlayer()
            }
            return
        }
        guard presentedPlayer?.presentingViewController == nil,
              presentedViewController == nil,
              view.window != nil else { return }
        let openState = PerformanceSignposts.begin(PerformanceSignposts.playerOpen)

        let playerVC: PlayerViewController
        if let existing = activePiPPlayer ?? reusablePlayer {
            playerVC = existing
        } else {
            playerVC = makePlayerViewController()
            reusablePlayer = playerVC
        }
        presentedPlayer = playerVC
        present(playerVC, animated: true) {
            PerformanceSignposts.end(PerformanceSignposts.playerOpen, openState)
        }
    }

    private func makePlayerViewController() -> PlayerViewController {
        let playerVC = PlayerViewController(environment: environment)
        playerVC.onPiPStateChanged = { [weak self] controller, isActive in
            self?.activePiPPlayer = isActive ? controller : nil
        }
        playerVC.onRestoreFromPiP = { [weak self] controller, completion in
            guard let self else {
                completion(false)
                return
            }
            if controller.presentingViewController != nil {
                completion(true)
                return
            }
            if self.presentedViewController != nil {
                self.dismiss(animated: false) { [weak self] in
                    guard let self, self.presentedViewController == nil else {
                        completion(false)
                        return
                    }
                    self.presentedPlayer = controller
                    self.present(controller, animated: true) {
                        completion(true)
                    }
                }
                return
            }
            self.presentedPlayer = controller
            self.present(controller, animated: true) {
                completion(true)
            }
        }
        playerVC.modalPresentationStyle = .fullScreen
        playerVC.modalPresentationCapturesStatusBarAppearance = true
        let zoomOptions = UIViewController.Transition.ZoomOptions()
        zoomOptions.interactiveDismissShouldBegin = { [weak playerVC] context in
            guard let playerVC else { return true }
            return playerVC.allowsInteractiveDismiss(at: context.location)
        }
        playerVC.preferredTransition = .zoom(options: zoomOptions) { [weak self] _ in
            guard let self,
                  self.environment.playbackController.currentItem != nil,
                  self.isMiniPlayerVisible,
                  self.miniPlayerView.window != nil,
                  !self.miniPlayerView.isHidden else {
                return nil
            }
            return self.miniPlayerView
        }
        return playerVC
    }

    func handleDidEnterBackground() {
        (presentedPlayer ?? activePiPPlayer ?? reusablePlayer)?.handleDidEnterBackground()
    }

    func handleWillEnterForeground() {
        (presentedPlayer ?? activePiPPlayer ?? reusablePlayer)?.handleWillEnterForeground()
    }

    func importExternalURLs(_ urls: [URL]) {
        let fileURLs = urls.filter(\.isFileURL)
        guard !fileURLs.isEmpty else { return }
        selectedTab = libraryTab

        let documentsURL = environment.fileStore.documentsURL

        Task { @MainActor [weak self] in
            guard let self else { return }
            let (externalURLsToImport, inboxURLsToClean, alreadyInDocuments) = await Task.detached(priority: .userInitiated) {
                let docsPath = documentsURL.resolvingSymlinksInPath().standardizedFileURL.path
                let docsPrefix = docsPath.hasSuffix("/") ? docsPath : docsPath + "/"
                let inboxPrefix = docsPrefix + "Inbox/"

                var external: [URL] = []
                var inbox: [URL] = []
                var inDocs = false

                for url in fileURLs {
                    let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                    if resolved.hasPrefix(inboxPrefix) {
                        external.append(url)
                        inbox.append(url)
                    } else if resolved.hasPrefix(docsPrefix) {
                        inDocs = true
                    } else {
                        external.append(url)
                    }
                }
                return (external, inbox, inDocs)
            }.value

            var addedIDs: [UUID] = []
            var failures: [ImportFailure] = []

            if !externalURLsToImport.isEmpty {
                let result = await self.environment.importService.importFiles(urls: externalURLsToImport)
                addedIDs.append(contentsOf: result.importedIDs)
                failures.append(contentsOf: result.failures)

                if !inboxURLsToClean.isEmpty {
                    Task.detached(priority: .utility) {
                        for inboxURL in inboxURLsToClean {
                            try? FileManager.default.removeItem(at: inboxURL)
                        }
                    }
                }
            }

            var syncHadChanges = false
            if alreadyInDocuments {
                let syncResult = await self.environment.librarySync.sync()
                syncHadChanges = syncResult.hasChanges
                addedIDs.append(contentsOf: syncResult.addedIDs)
                failures.append(contentsOf: syncResult.failures)
            }

            if !addedIDs.isEmpty || syncHadChanges {
                async let libReload: Void = self.environment.libraryStore.reload()
                async let queueReload: Void = self.environment.queueStore.reload()
                _ = await (libReload, queueReload)
            }

            if !addedIDs.isEmpty {
                self.environment.libraryStore.highlightBriefly(addedIDs)
                self.showToast("Added to Library")
            }
            if !failures.isEmpty {
                ImportErrorAlert.present(for: failures, from: self)
            }
        }
    }

    func handleSyncResult(_ result: LibrarySyncResult) {
        if !result.removedIDs.isEmpty {
            for removedID in result.removedIDs {
                environment.playbackController.handleItemDeleted(id: removedID)
            }
        }
        if !result.incomingAddedIDs.isEmpty {
            selectedTab = libraryTab
            environment.libraryStore.highlightBriefly(result.incomingAddedIDs)
            showToast("Added to Library")
        }
        if !result.failures.isEmpty {
            ImportErrorAlert.present(for: result.failures, from: self)
        }
    }

    func showToast(_ message: String) {
        if selectedTab === searchTab {
            ToastView.show(
                message: message,
                in: view,
                above: view.keyboardLayoutGuide.topAnchor,
                bottomOffset: 14
            )
            return
        }
        if isMiniPlayerVisible {
            ToastView.show(
                message: message,
                in: view,
                above: miniPlayerView.topAnchor,
                bottomOffset: 12
            )
        } else {
            ToastView.show(
                message: message,
                in: view,
                above: tabBar.topAnchor,
                bottomOffset: 14
            )
        }
    }
}

extension RootTabBarController: UITabBarControllerDelegate {
    func tabBarController(
        _ tabBarController: UITabBarController,
        didSelectTab selectedTab: UITab,
        previousTab: UITab?
    ) {
        updateMiniPlayerVisibility()
    }
}
