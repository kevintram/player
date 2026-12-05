import UIKit

final class LibraryViewController: UIViewController {
    private enum Section: Int {
        case continuePlaying
        case main
    }

    /// The same item can sit in the shelf and the list at once, so rows are keyed by section too.
    private enum Row: Hashable {
        case shelf(UUID)
        case list(UUID)

        var itemID: UUID {
            switch self {
            case .shelf(let id), .list(let id): return id
            }
        }
    }

    private struct NowPlaying: Equatable {
        var itemID: UUID?
        var isPlaying: Bool
    }

    private let environment: AppEnvironment
    private lazy var importCoordinator = ImportCoordinator(
        importService: environment.importService,
        presenter: self
    )

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, Row>!

    private var lastRenderedRecords: [UUID: MediaItemRecord] = [:]
    private var lastRenderedHighlights: Set<UUID> = []
    private var lastRenderedNowPlaying = NowPlaying(itemID: nil, isPlaying: false)

    var onSelectItem: ((MediaItemRecord) -> Void)?
    var onPlayNext: ((MediaItemRecord) -> Void)?
    var onPlayLast: ((MediaItemRecord) -> Void)?
    var onFirstLibraryRender: (() -> Void)?
    private var hasReportedFirstRender = false

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.background
        title = "Library"
        navigationItem.largeTitleDisplayMode = .inline

        setupNavigationBar()
        setupCollectionView()
        configureDataSource()
    }

    override func updateProperties() {
        super.updateProperties()
        // Automatically tracked by UIKit in iOS 26 whenever the @Observable stores read here change.
        renderCurrentState()
    }

    private func renderCurrentState() {
        let store = environment.libraryStore
        let playback = environment.playbackController
        applyState(
            allItems: store.items,
            visibleItems: store.filteredItems,
            selectedFilter: store.filter,
            highlightedIDs: store.highlightedIDs,
            nowPlaying: NowPlaying(itemID: playback.currentItem?.id, isPlaying: playback.isPlaying)
        )
    }

    // MARK: - Setup

    private func setupNavigationBar() {
        let chooseFilesAction = UIAction(
            title: "Choose Files",
            image: UIImage(systemName: "folder")
        ) { [weak self] _ in
            self?.presentFilesPicker()
        }

        let choosePhotosAction = UIAction(
            title: "Choose from Photos",
            image: UIImage(systemName: "photo.on.rectangle")
        ) { [weak self] _ in
            self?.presentPhotosPicker()
        }

        let menu = UIMenu(children: [chooseFilesAction, choosePhotosAction])
        let addItem = UIBarButtonItem(
            title: "Add",
            image: UIImage(systemName: "plus"),
            primaryAction: nil,
            menu: menu
        )
        addItem.accessibilityLabel = "Add Media"
        navigationItem.rightBarButtonItem = addItem
    }

    private func setupCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = ThemeColors.background
        listConfig.headerMode = .supplementary
        listConfig.showsSeparators = false
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                  case .list(let itemID)? = self.dataSource.itemIdentifier(for: indexPath),
                  let item = self.environment.libraryStore.item(withID: itemID),
                  item.importState == .ready else {
                return nil
            }
            let deleteAction = UIContextualAction(style: .destructive, title: "Delete") { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                Task { @MainActor in
                    await self.environment.libraryStore.deleteItem(id: itemID)
                    self.renderCurrentState()
                    completion(true)
                }
            }
            return UISwipeActionsConfiguration(actions: [deleteAction])
        }

        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, layoutEnvironment in
            switch self?.dataSource?.sectionIdentifier(for: sectionIndex) {
            case .continuePlaying:
                return Self.makeShelfSection()
            case .main, nil:
                var config = listConfig
                if sectionIndex > 0 {
                    // The shelf's bottom inset already separates it from the chips.
                    config.headerTopPadding = 0
                }
                return NSCollectionLayoutSection.list(using: config, layoutEnvironment: layoutEnvironment)
            }
        }
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = ThemeColors.background
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private static func makeShelfSection() -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(
            widthDimension: .absolute(ContinuePlayingCell.cardWidth),
            heightDimension: .estimated(230)
        )
        let group = NSCollectionLayoutGroup.horizontal(
            layoutSize: size,
            subitems: [NSCollectionLayoutItem(layoutSize: size)]
        )
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 12
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 20, trailing: 20)
        section.boundarySupplementaryItems = [
            NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
                elementKind: ContinuePlayingHeaderView.elementKind,
                alignment: .top
            )
        ]
        return section
    }

    private func makeEmptyLibraryConfiguration() -> UIContentUnavailableConfiguration {
        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(
            systemName: "tray.and.arrow.down",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 52, weight: .regular)
        )
        config.imageProperties.tintColor = ThemeColors.secondaryInk
        config.text = "Add Audio & Video"
        config.textProperties.color = ThemeColors.primaryInk
        config.secondaryText = "From Files, Photos or another app."
        config.secondaryTextProperties.color = ThemeColors.secondaryInk

        var filesButton = UIButton.Configuration.filled()
        filesButton.title = "Choose Files"
        filesButton.cornerStyle = .capsule
        filesButton.baseBackgroundColor = ThemeColors.invertedBackground
        filesButton.baseForegroundColor = ThemeColors.invertedInk
        filesButton.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 26, bottom: 13, trailing: 26)
        config.button = filesButton
        config.buttonProperties.primaryAction = UIAction { [weak self] _ in
            self?.presentFilesPicker()
        }

        var photosButton = UIButton.Configuration.plain()
        photosButton.title = "Choose from Photos"
        photosButton.baseForegroundColor = ThemeColors.primaryInk
        config.secondaryButton = photosButton
        config.secondaryButtonProperties.primaryAction = UIAction { [weak self] _ in
            self?.presentPhotosPicker()
        }
        return config
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<MediaItemCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            let playback = self.environment.playbackController
            cell.configure(
                with: item,
                isHighlighted: self.environment.libraryStore.highlightedIDs.contains(itemID),
                rowState: playback.rowState(for: itemID),
                levelMeter: playback.levelMeter,
                loader: self.environment.artworkLoader
            )
        }

        let shelfRegistration = UICollectionView.CellRegistration<ContinuePlayingCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            let playback = self.environment.playbackController
            cell.configure(
                with: item,
                rowState: playback.rowState(for: itemID),
                levelMeter: playback.levelMeter,
                loader: self.environment.artworkLoader
            )
        }

        let shelfHeaderRegistration = UICollectionView.SupplementaryRegistration<ContinuePlayingHeaderView>(
            elementKind: ContinuePlayingHeaderView.elementKind
        ) { _, _, _ in }

        let headerRegistration = UICollectionView.SupplementaryRegistration<LibraryFilterHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, _ in
            guard let self else { return }
            headerView.updateSelectedFilter(self.environment.libraryStore.filter)
            headerView.onSelectFilter = { [weak self] filter in
                self?.environment.libraryStore.filter = filter
            }
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Row>(
            collectionView: collectionView
        ) { collectionView, indexPath, row in
            switch row {
            case .shelf(let itemID):
                return collectionView.dequeueConfiguredReusableCell(using: shelfRegistration, for: indexPath, item: itemID)
            case .list(let itemID):
                return collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
            }
        }

        dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
            if kind == ContinuePlayingHeaderView.elementKind {
                return collectionView.dequeueConfiguredReusableSupplementary(using: shelfHeaderRegistration, for: indexPath)
            }
            return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    // MARK: - State Rendering

    /// Started-but-unfinished items plus the current one (even a replayed, finished one while it plays),
    /// most recently played first.
    /// The filter chips sit below the shelf, so they don't apply to it.
    private static func shelfItems(from allItems: [MediaItemRecord], nowPlaying: NowPlaying) -> [MediaItemRecord] {
        let currentItemID = nowPlaying.itemID
        return allItems
            .filter { item in
                guard item.importState == .ready, item.duration > 0 else { return false }
                if item.id == currentItemID { return !item.isPlayed || nowPlaying.isPlaying }
                return !item.isPlayed && item.position > 0
            }
            .sorted { lhs, rhs in
                if (lhs.id == currentItemID) != (rhs.id == currentItemID) { return lhs.id == currentItemID }
                let lhsDate = lhs.lastPlayedAt ?? .distantPast
                let rhsDate = rhs.lastPlayedAt ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.dateAdded > rhs.dateAdded
            }
    }

    private func applyState(
        allItems: [MediaItemRecord],
        visibleItems: [MediaItemRecord],
        selectedFilter: LibraryFilter,
        highlightedIDs: Set<UUID>,
        nowPlaying: NowPlaying
    ) {
        let isCompletelyEmpty = allItems.isEmpty
        collectionView.isHidden = isCompletelyEmpty
        if isCompletelyEmpty {
            if contentUnavailableConfiguration == nil {
                contentUnavailableConfiguration = makeEmptyLibraryConfiguration()
            }
            collectionView.backgroundView = nil
        } else {
            contentUnavailableConfiguration = nil
        }

        if let mainIndex = dataSource.snapshot().indexOfSection(.main),
           let header = collectionView.supplementaryView(
               forElementKind: UICollectionView.elementKindSectionHeader,
               at: IndexPath(item: 0, section: mainIndex)
           ) as? LibraryFilterHeaderView {
            header.updateSelectedFilter(selectedFilter)
        }

        if !isCompletelyEmpty && visibleItems.isEmpty {
            var filterConfig = UIContentUnavailableConfiguration.empty()
            filterConfig.secondaryText = selectedFilter == .audio ? "No Audio Files" : "No Video Files"
            filterConfig.secondaryTextProperties.color = ThemeColors.secondaryInk
            if let existing = collectionView.backgroundView as? UIContentUnavailableView {
                existing.configuration = filterConfig
            } else {
                collectionView.backgroundView = UIContentUnavailableView(configuration: filterConfig)
            }
        } else if !isCompletelyEmpty {
            collectionView.backgroundView = nil
        }

        var snapshot = NSDiffableDataSourceSnapshot<Section, Row>()
        if !isCompletelyEmpty {
            let shelf = Self.shelfItems(from: allItems, nowPlaying: nowPlaying)
            if !shelf.isEmpty {
                snapshot.appendSections([.continuePlaying])
                snapshot.appendItems(shelf.map { .shelf($0.id) }, toSection: .continuePlaying)
            }
            snapshot.appendSections([.main])
            snapshot.appendItems(visibleItems.map { .list($0.id) }, toSection: .main)
        }

        // Reconfigure items whose record, highlight or now-playing state changed since the last render.
        var changedIDs: Set<UUID> = []
        var newRenderedRecords: [UUID: MediaItemRecord] = [:]
        for item in allItems {
            newRenderedRecords[item.id] = item
            guard let previous = lastRenderedRecords[item.id] else { continue }
            let highlightChanged = highlightedIDs.contains(item.id) != lastRenderedHighlights.contains(item.id)
            if previous != item || highlightChanged {
                changedIDs.insert(item.id)
            }
        }
        if nowPlaying != lastRenderedNowPlaying {
            changedIDs.formUnion([nowPlaying.itemID, lastRenderedNowPlaying.itemID].compactMap { $0 })
        }

        let currentSnapshot = dataSource.snapshot()
        let structureChanged = snapshot.sectionIdentifiers != currentSnapshot.sectionIdentifiers
            || snapshot.itemIdentifiers != currentSnapshot.itemIdentifiers
        let rowsToReconfigure = changedIDs
            .flatMap { [Row.shelf($0), Row.list($0)] }
            .filter { snapshot.indexOfItem($0) != nil && currentSnapshot.indexOfItem($0) != nil }

        let shouldReportFirstRender = !hasReportedFirstRender && environment.libraryStore.hasCompletedInitialLoad
        if shouldReportFirstRender {
            hasReportedFirstRender = true
        }

        if structureChanged || !rowsToReconfigure.isEmpty {
            if !rowsToReconfigure.isEmpty {
                snapshot.reconfigureItems(rowsToReconfigure)
            }
            dataSource.apply(snapshot, animatingDifferences: view.window != nil && structureChanged && !shouldReportFirstRender) { [weak self] in
                if shouldReportFirstRender {
                    self?.onFirstLibraryRender?()
                    self?.onFirstLibraryRender = nil
                }
            }
        } else if shouldReportFirstRender {
            onFirstLibraryRender?()
            onFirstLibraryRender = nil
        }

        lastRenderedRecords = newRenderedRecords
        lastRenderedHighlights = highlightedIDs
        lastRenderedNowPlaying = nowPlaying
    }

    // MARK: - Import Actions

    private func presentFilesPicker() {
        importCoordinator.presentFilesPicker { [weak self] result in
            guard let self else { return }
            if !result.failures.isEmpty {
                ImportErrorAlert.present(for: result.failures, from: self)
            }
        }
    }

    private func presentPhotosPicker() {
        importCoordinator.presentPhotosPicker { [weak self] result in
            guard let self else { return }
            if !result.failures.isEmpty {
                ImportErrorAlert.present(for: result.failures, from: self)
            }
        }
    }
}

extension LibraryViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PlayingBarsHosting)?.setBarsOnScreen(true)
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? PlayingBarsHosting)?.setBarsOnScreen(false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let itemID = dataSource.itemIdentifier(for: indexPath)?.itemID,
              let item = environment.libraryStore.item(withID: itemID),
              item.importState == .ready else {
            return
        }
        onSelectItem?(item)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let itemID = dataSource.itemIdentifier(for: indexPath)?.itemID,
              let item = environment.libraryStore.item(withID: itemID),
              item.importState == .ready else {
            return nil
        }

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            var actions: [UIMenuElement] = []

            if let onPlayNext = self.onPlayNext {
                actions.append(UIAction(
                    title: "Play Next",
                    image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")
                ) { _ in
                    onPlayNext(item)
                })
            }
            if let onPlayLast = self.onPlayLast {
                actions.append(UIAction(
                    title: "Play Last",
                    image: UIImage(systemName: "text.line.last.and.arrowtriangle.forward")
                ) { _ in
                    onPlayLast(item)
                })
            }

            let isPlayed = item.isPlayed
            actions.append(UIAction(
                title: isPlayed ? "Mark as Unplayed" : "Mark as Played",
                image: UIImage(systemName: isPlayed ? "circle" : "checkmark.circle")
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.setPlayed(!isPlayed, for: itemID)
                }
            })

            let deleteAction = UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                Task { @MainActor in
                    await self?.environment.libraryStore.deleteItem(id: itemID)
                }
            }
            actions.append(deleteAction)
            return UIMenu(children: actions)
        }
    }
}

extension LibraryViewController {
    /// Goes through the player for the loaded item so its in-memory state and saved progress stay in step.
    private func setPlayed(_ isPlayed: Bool, for itemID: UUID) async {
        let playback = environment.playbackController
        if playback.currentItem?.id == itemID {
            await playback.setCurrentItemPlayed(isPlayed)
        } else {
            await environment.libraryStore.setPlayed(isPlayed, for: itemID)
        }
    }
}

extension LibraryViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for (bucket, filenames) in artworkFilenames(at: indexPaths) {
            environment.artworkLoader.prefetch(filenames: filenames, bucket: bucket)
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for (bucket, filenames) in artworkFilenames(at: indexPaths) {
            environment.artworkLoader.cancelPrefetch(filenames: filenames, bucket: bucket)
        }
    }

    /// Shelf cards load the large artwork; list rows load thumbnails.
    private func artworkFilenames(at indexPaths: [IndexPath]) -> [ArtworkLoader.SizeBucket: [String]] {
        guard let dataSource else { return [:] }
        var result: [ArtworkLoader.SizeBucket: [String]] = [:]
        for indexPath in indexPaths {
            guard let row = dataSource.itemIdentifier(for: indexPath),
                  let file = environment.libraryStore.item(withID: row.itemID)?.artworkFile else { continue }
            switch row {
            case .shelf: result[.large, default: []].append(file)
            case .list: result[.thumbnail, default: []].append(file)
            }
        }
        return result
    }
}
