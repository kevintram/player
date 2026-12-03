import UIKit

final class LibraryViewController: UIViewController {
    private enum Section: Int {
        case main
    }

    private let environment: AppEnvironment
    private lazy var importCoordinator = ImportCoordinator(
        importService: environment.importService,
        presenter: self
    )

    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, UUID>!
    private let emptyView = EmptyLibraryView()
    private let filterEmptyLabel = UILabel()

    private var lastRenderedRecords: [UUID: MediaItemRecord] = [:]
    private var lastRenderedHighlights: Set<UUID> = []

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
        navigationController?.navigationBar.prefersLargeTitles = true
        navigationItem.largeTitleDisplayMode = .inline

        setupNavigationBar()
        setupCollectionView()
        setupEmptyStates()
        configureDataSource()
    }

    override func updateProperties() {
        super.updateProperties()
        // Automatically tracked by UIKit in iOS 26 whenever @Observable LibraryStore changes.
        let store = environment.libraryStore
        let allItems = store.items
        let visibleItems = store.filteredItems
        let selectedFilter = store.filter
        let highlightedIDs = store.highlightedIDs

        applyState(
            allItems: allItems,
            visibleItems: visibleItems,
            selectedFilter: selectedFilter,
            highlightedIDs: highlightedIDs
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
                  let itemID = self.dataSource.itemIdentifier(for: indexPath),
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
                    self.applyState(
                        allItems: self.environment.libraryStore.items,
                        visibleItems: self.environment.libraryStore.filteredItems,
                        selectedFilter: self.environment.libraryStore.filter,
                        highlightedIDs: self.environment.libraryStore.highlightedIDs
                    )
                    completion(true)
                }
            }
            return UISwipeActionsConfiguration(actions: [deleteAction])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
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

    private func setupEmptyStates() {
        emptyView.onChooseFiles = { [weak self] in
            self?.presentFilesPicker()
        }
        emptyView.onChooseFromPhotos = { [weak self] in
            self?.presentPhotosPicker()
        }
        emptyView.translatesAutoresizingMaskIntoConstraints = false
        emptyView.isHidden = true
        view.addSubview(emptyView)

        filterEmptyLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular)
        )
        filterEmptyLabel.adjustsFontForContentSizeCategory = true
        filterEmptyLabel.textColor = ThemeColors.secondaryInk
        filterEmptyLabel.textAlignment = .center
        filterEmptyLabel.isHidden = true
        filterEmptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(filterEmptyLabel)

        NSLayoutConstraint.activate([
            emptyView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            emptyView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            filterEmptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            filterEmptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<MediaItemCell, UUID> { [weak self] cell, _, itemID in
            guard let self, let item = self.environment.libraryStore.item(withID: itemID) else { return }
            let isHighlighted = self.environment.libraryStore.highlightedIDs.contains(itemID)
            cell.configure(with: item, isHighlighted: isHighlighted, loader: self.environment.artworkLoader)
        }

        let headerRegistration = UICollectionView.SupplementaryRegistration<LibraryFilterHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] headerView, _, _ in
            guard let self else { return }
            headerView.updateSelectedFilter(self.environment.libraryStore.filter)
            headerView.onSelectFilter = { [weak self] filter in
                self?.environment.libraryStore.filter = filter
            }
        }

        dataSource = UICollectionViewDiffableDataSource<Section, UUID>(
            collectionView: collectionView
        ) { collectionView, indexPath, itemID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: itemID)
        }

        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
    }

    // MARK: - State Rendering

    private func applyState(
        allItems: [MediaItemRecord],
        visibleItems: [MediaItemRecord],
        selectedFilter: LibraryFilter,
        highlightedIDs: Set<UUID>
    ) {
        let isCompletelyEmpty = allItems.isEmpty
        emptyView.isHidden = !isCompletelyEmpty
        collectionView.isHidden = isCompletelyEmpty

        if let header = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: 0)
        ) as? LibraryFilterHeaderView {
            header.updateSelectedFilter(selectedFilter)
        }

        if !isCompletelyEmpty && visibleItems.isEmpty {
            filterEmptyLabel.text = selectedFilter == .audio ? "No Audio Files" : "No Video Files"
            filterEmptyLabel.isHidden = false
        } else {
            filterEmptyLabel.isHidden = true
        }

        let visibleIDs = visibleItems.map(\.id)
        let currentSnapshotIDs = dataSource.snapshot().itemIdentifiers
        var changedIDs: [UUID] = []

        var newRenderedRecords: [UUID: MediaItemRecord] = [:]
        for item in visibleItems {
            newRenderedRecords[item.id] = item
            let prevRecord = lastRenderedRecords[item.id]
            let highlightChanged = highlightedIDs.contains(item.id) != lastRenderedHighlights.contains(item.id)
            if prevRecord != nil && (prevRecord != item || highlightChanged) {
                changedIDs.append(item.id)
            }
        }

        let structureChanged = (visibleIDs != currentSnapshotIDs)
            || (isCompletelyEmpty != dataSource.snapshot().sectionIdentifiers.isEmpty)

        let shouldReportFirstRender = !hasReportedFirstRender && environment.libraryStore.hasCompletedInitialLoad
        if shouldReportFirstRender {
            hasReportedFirstRender = true
        }

        if structureChanged || !changedIDs.isEmpty {
            var snapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
            if !isCompletelyEmpty {
                snapshot.appendSections([.main])
                snapshot.appendItems(visibleIDs, toSection: .main)
                let idsToReconfigure = changedIDs.filter { snapshot.indexOfItem($0) != nil }
                if !idsToReconfigure.isEmpty {
                    snapshot.reconfigureItems(idsToReconfigure)
                }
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
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let itemID = dataSource.itemIdentifier(for: indexPath),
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
              let itemID = dataSource.itemIdentifier(for: indexPath),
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

extension LibraryViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        let filenames = indexPaths.compactMap { indexPath -> String? in
            guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
            return environment.libraryStore.item(withID: id)?.artworkFile
        }
        environment.artworkLoader.prefetch(filenames: filenames, bucket: .thumbnail)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        let filenames = indexPaths.compactMap { indexPath -> String? in
            guard let id = dataSource.itemIdentifier(for: indexPath) else { return nil }
            return environment.libraryStore.item(withID: id)?.artworkFile
        }
        environment.artworkLoader.cancelPrefetch(filenames: filenames, bucket: .thumbnail)
    }
}
