import UIKit

final class UpNextViewController: UIViewController {
    private enum Section: Int {
        case queue
    }

    private let environment: AppEnvironment
    private let backdropScrimView = UIView()
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Section, UUID>!
    private let headerStack = UIStackView()
    private let clearButton = UIButton(type: .system)
    private let emptyLabel = UILabel()
    private var lastRenderedEntries: [UUID: QueueItemRecord] = [:]

    var onSelectEntry: ((QueueItemRecord) -> Void)?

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
        view.backgroundColor = .clear
        setupBackdrop()
        setupHeader()
        setupCollectionView()
        setupEmptyState()
        configureDataSource()

        Task { @MainActor [weak self] in
            await self?.environment.queueStore.reload()
        }
    }

    private static let scrimBaseColor = UIColor(red: 0.03, green: 0.03, blue: 0.035, alpha: 1)
    private static var mediumScrimAlpha: CGFloat {
        // On iOS 26.1+, both detents share .systemUltraThinMaterialDark so dragging between
        // .medium and .large never swaps visual effect classes (eliminating mid-drag flashes).
        if #available(iOS 26.1, *) { return 0.54 }
        return 0.82
    }
    private static var expandedScrimAlpha: CGFloat {
        if #available(iOS 26.1, *) { return 0.78 }
        return 0.88
    }

    private func setupBackdrop() {
        backdropScrimView.backgroundColor = Self.scrimBaseColor
        backdropScrimView.alpha = Self.mediumScrimAlpha
        backdropScrimView.isUserInteractionEnabled = false
        backdropScrimView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropScrimView)

        NSLayoutConstraint.activate([
            backdropScrimView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropScrimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropScrimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropScrimView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let windowHeight = view.window?.bounds.height ?? 0
        let targetAlpha: CGFloat
        if windowHeight > 0 {
            let progress = min(max((view.bounds.height - windowHeight * 0.56) / (windowHeight * 0.28), 0), 1)
            targetAlpha = Self.mediumScrimAlpha + progress * (Self.expandedScrimAlpha - Self.mediumScrimAlpha)
        } else {
            targetAlpha = Self.mediumScrimAlpha
        }
        if abs(backdropScrimView.alpha - targetAlpha) > 0.001 {
            backdropScrimView.alpha = targetAlpha
        }
    }

    override func updateProperties() {
        super.updateProperties()
        let entries = environment.queueStore.entries
        applyEntries(entries)
    }

    private func setupHeader() {
        let titleLabel = UILabel()
        titleLabel.text = "Up Next"
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 22, weight: .bold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk

        var clearConfig = UIButton.Configuration.filled()
        clearConfig.title = "Clear"
        clearConfig.cornerStyle = .capsule
        clearConfig.baseBackgroundColor = UIColor.tertiarySystemFill
        clearConfig.baseForegroundColor = ThemeColors.primaryInk
        clearConfig.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        clearConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .systemFont(ofSize: 14, weight: .semibold)
            return out
        }
        clearButton.configuration = clearConfig
        clearButton.addAction(UIAction { [weak self] _ in
            Task { @MainActor in
                await self?.environment.queueStore.clear()
            }
        }, for: .touchUpInside)

        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(clearButton)
        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.distribution = .equalSpacing
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerStack)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            headerStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            headerStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20)
        ])
    }

    private func setupCollectionView() {
        var listConfig = UICollectionLayoutListConfiguration(appearance: .plain)
        listConfig.backgroundColor = .clear
        listConfig.showsSeparators = false
        listConfig.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
            guard let self,
                  let entryID = self.dataSource.itemIdentifier(for: indexPath) else {
                return nil
            }
            let removeAction = UIContextualAction(style: .destructive, title: "Remove") { [weak self] _, _, completion in
                guard let self else {
                    completion(false)
                    return
                }
                Task { @MainActor in
                    await self.environment.queueStore.remove(entryID: entryID)
                    self.applyEntries(self.environment.queueStore.entries)
                    completion(true)
                }
            }
            removeAction.backgroundColor = .systemRed
            return UISwipeActionsConfiguration(actions: [removeAction])
        }

        let layout = UICollectionViewCompositionalLayout.list(using: listConfig)
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.dragInteractionEnabled = true
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupEmptyState() {
        emptyLabel.text = "Nothing queued up next."
        emptyLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular)
        )
        emptyLabel.adjustsFontForContentSizeCategory = true
        emptyLabel.textColor = ThemeColors.secondaryInk
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }

    private func configureDataSource() {
        let cellRegistration = UICollectionView.CellRegistration<UpNextCell, UUID> { [weak self] cell, _, entryID in
            guard let self,
                  let entry = self.environment.queueStore.entry(withID: entryID) else {
                return
            }
            cell.configure(with: entry.item, loader: self.environment.artworkLoader)
            cell.accessories = [.reorder(displayed: .always)]
        }

        dataSource = UICollectionViewDiffableDataSource<Section, UUID>(
            collectionView: collectionView
        ) { collectionView, indexPath, entryID in
            collectionView.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: entryID)
        }

        dataSource.reorderingHandlers.canReorderItem = { _ in true }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let finalIDs = transaction.finalSnapshot.itemIdentifiers
            Task { @MainActor in
                await self.environment.queueStore.reorder(entryIDs: finalIDs)
            }
        }
    }

    private func applyEntries(_ entries: [QueueItemRecord]) {
        clearButton.isHidden = entries.isEmpty
        emptyLabel.isHidden = !entries.isEmpty

        let ids = entries.map(\.entryID)
        let currentSnapshot = dataSource.snapshot()
        let currentIDs = currentSnapshot.itemIdentifiers
        var changedIDs: [UUID] = []
        var newMap: [UUID: QueueItemRecord] = [:]

        for entry in entries {
            newMap[entry.entryID] = entry
            if let prev = lastRenderedEntries[entry.entryID], prev.item != entry.item {
                changedIDs.append(entry.entryID)
            }
        }

        if ids != currentIDs || !changedIDs.isEmpty {
            var snapshot = NSDiffableDataSourceSnapshot<Section, UUID>()
            snapshot.appendSections([.queue])
            snapshot.appendItems(ids, toSection: .queue)
            let validChanged = changedIDs.filter {
                currentSnapshot.indexOfItem($0) != nil && snapshot.indexOfItem($0) != nil
            }
            if !validChanged.isEmpty {
                snapshot.reconfigureItems(validChanged)
            }
            dataSource.apply(snapshot, animatingDifferences: view.window != nil && ids != currentIDs)
        }

        lastRenderedEntries = newMap
    }
}

extension UpNextViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let entryID = dataSource.itemIdentifier(for: indexPath),
              let entry = environment.queueStore.entry(withID: entryID) else {
            return
        }
        onSelectEntry?(entry)
    }
}

extension UpNextViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        let filenames = indexPaths.compactMap { indexPath -> String? in
            guard let entryID = dataSource.itemIdentifier(for: indexPath) else { return nil }
            return environment.queueStore.entry(withID: entryID)?.item.artworkFile
        }
        environment.artworkLoader.prefetch(filenames: filenames, bucket: .thumbnail)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        guard let dataSource else { return }
        let filenames = indexPaths.compactMap { indexPath -> String? in
            guard let entryID = dataSource.itemIdentifier(for: indexPath) else { return nil }
            return environment.queueStore.entry(withID: entryID)?.item.artworkFile
        }
        environment.artworkLoader.cancelPrefetch(filenames: filenames, bucket: .thumbnail)
    }
}

private final class UpNextCell: UICollectionViewListCell {
    private let artworkView = ArtworkTileView(cornerRadius: 10)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.resetForReuse()
        titleLabel.text = nil
        subtitleLabel.text = nil
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        var config = UIBackgroundConfiguration.listCell()
        config.backgroundColor = state.isHighlighted ? ThemeColors.highlightRowBackground : .clear
        backgroundConfiguration = config
    }

    private func setupViews() {
        artworkView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(artworkView)

        titleLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .semibold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 1

        subtitleLabel.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        )
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        subtitleLabel.numberOfLines = 1

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            artworkView.widthAnchor.constraint(equalToConstant: 48),
            artworkView.heightAnchor.constraint(equalToConstant: 48),
            artworkView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            artworkView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            artworkView.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 10),
            artworkView.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10),

            stack.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -10)
        ])
    }

    func configure(with item: MediaItemRecord, loader: ArtworkLoader) {
        artworkView.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: false,
            loader: loader
        )
        titleLabel.text = item.title
        subtitleLabel.text = "\(item.format) · \(DurationFormatter.formatLength(item.duration))"
    }
}
