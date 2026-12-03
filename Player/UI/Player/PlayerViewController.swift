import UIKit

final class PlayerViewController: UIViewController {
    private let environment: AppEnvironment

    private let glowImageView = UIImageView()
    private let glowBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let dismissButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let dismissButton = UIButton(type: .system)
    private let moreButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let moreButton = UIButton(type: .system)

    let mediaContainer = UIView()
    private let artworkShadowContainer = UIView()
    private let artworkTile = ArtworkTileView(cornerRadius: 24)
    private var mediaAspectConstraint: NSLayoutConstraint?

    private let titleLabel = UILabel()
    private let formatLabel = UILabel()
    private let scrubber = ScrubberControl()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()

    private let skipBackButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    private let skipForwardButton = UIButton(type: .system)
    let toolbarView = PlayerToolbarView()

    private var currentGlowArtworkFile: String?
    private var glowLoadTask: Task<Void, Never>?
    private var lastMenuState: (UUID, Bool)?
    private var transportStack: UIStackView!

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
        setupAmbientGlow()
        setupTopBar()
        setupMediaArea()
        setupTrackInfo()
        setupScrubber()
        setupTransport()
        setupToolbar()
    }

    override func updateProperties() {
        super.updateProperties()
        let playback = environment.playbackController
        let item = playback.currentItem
        let isPlaying = playback.isPlaying
        let position = playback.position
        let duration = playback.duration
        let rate = playback.rate

        guard let item else {
            if presentingViewController != nil && !isBeingDismissed {
                dismiss(animated: true)
            }
            return
        }

        render(item: item, isPlaying: isPlaying, position: position, duration: duration, rate: rate)
    }

    // MARK: - Setup

    private func setupAmbientGlow() {
        glowImageView.contentMode = .scaleAspectFill
        glowImageView.alpha = 0.28
        glowImageView.clipsToBounds = true
        glowImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowImageView)

        glowBlurView.alpha = 0.85
        glowBlurView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowBlurView)

        // Mask the glow smoothly so it fades cleanly into the pure white/black lower canvas.
        let fadeMask = CAGradientLayer()
        fadeMask.colors = [
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.6).cgColor,
            UIColor.clear.cgColor
        ]
        fadeMask.locations = [0, 0.45, 0.72]
        glowImageView.layer.mask = fadeMask

        NSLayoutConstraint.activate([
            glowImageView.topAnchor.constraint(equalTo: view.topAnchor),
            glowImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glowImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glowImageView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.65),

            glowBlurView.topAnchor.constraint(equalTo: glowImageView.topAnchor),
            glowBlurView.leadingAnchor.constraint(equalTo: glowImageView.leadingAnchor),
            glowBlurView.trailingAnchor.constraint(equalTo: glowImageView.trailingAnchor),
            glowBlurView.bottomAnchor.constraint(equalTo: glowImageView.bottomAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        glowImageView.layer.mask?.frame = glowImageView.bounds
    }

    private func setupTopBar() {
        dismissButtonGlass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(dismissButtonGlass)

        let chevronConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        dismissButton.setImage(UIImage(systemName: "chevron.down", withConfiguration: chevronConfig), for: .normal)
        dismissButton.tintColor = ThemeColors.primaryInk
        dismissButton.accessibilityLabel = "Close Player"
        dismissButton.addAction(UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        }, for: .touchUpInside)
        dismissButton.translatesAutoresizingMaskIntoConstraints = false
        dismissButtonGlass.contentView.addSubview(dismissButton)

        moreButtonGlass.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(moreButtonGlass)

        let moreConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .bold)
        moreButton.setImage(UIImage(systemName: "ellipsis", withConfiguration: moreConfig), for: .normal)
        moreButton.tintColor = ThemeColors.primaryInk
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.accessibilityLabel = "More Options"
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        moreButtonGlass.contentView.addSubview(moreButton)

        NSLayoutConstraint.activate([
            dismissButtonGlass.widthAnchor.constraint(equalToConstant: 40),
            dismissButtonGlass.heightAnchor.constraint(equalToConstant: 40),
            dismissButtonGlass.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            dismissButtonGlass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),

            dismissButton.topAnchor.constraint(equalTo: dismissButtonGlass.contentView.topAnchor),
            dismissButton.leadingAnchor.constraint(equalTo: dismissButtonGlass.contentView.leadingAnchor),
            dismissButton.trailingAnchor.constraint(equalTo: dismissButtonGlass.contentView.trailingAnchor),
            dismissButton.bottomAnchor.constraint(equalTo: dismissButtonGlass.contentView.bottomAnchor),

            moreButtonGlass.widthAnchor.constraint(equalToConstant: 40),
            moreButtonGlass.heightAnchor.constraint(equalToConstant: 40),
            moreButtonGlass.topAnchor.constraint(equalTo: dismissButtonGlass.topAnchor),
            moreButtonGlass.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

            moreButton.topAnchor.constraint(equalTo: moreButtonGlass.contentView.topAnchor),
            moreButton.leadingAnchor.constraint(equalTo: moreButtonGlass.contentView.leadingAnchor),
            moreButton.trailingAnchor.constraint(equalTo: moreButtonGlass.contentView.trailingAnchor),
            moreButton.bottomAnchor.constraint(equalTo: moreButtonGlass.contentView.bottomAnchor)
        ])
    }

    private func setupMediaArea() {
        mediaContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mediaContainer)

        artworkShadowContainer.layer.shadowColor = UIColor.black.cgColor
        artworkShadowContainer.layer.shadowOpacity = 0.22
        artworkShadowContainer.layer.shadowRadius = 24
        artworkShadowContainer.layer.shadowOffset = CGSize(width: 0, height: 14)
        artworkShadowContainer.translatesAutoresizingMaskIntoConstraints = false
        mediaContainer.addSubview(artworkShadowContainer)

        artworkTile.translatesAutoresizingMaskIntoConstraints = false
        artworkShadowContainer.addSubview(artworkTile)

        let preferredWidth = mediaContainer.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -76)
        preferredWidth.priority = .defaultHigh
        let aspect = mediaContainer.heightAnchor.constraint(equalTo: mediaContainer.widthAnchor, multiplier: 1.0)
        aspect.priority = UILayoutPriority(999)
        mediaAspectConstraint = aspect

        NSLayoutConstraint.activate([
            mediaContainer.topAnchor.constraint(equalTo: dismissButtonGlass.bottomAnchor, constant: 20),
            mediaContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            preferredWidth,
            mediaContainer.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
            mediaContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
            mediaContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            aspect,

            artworkShadowContainer.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
            artworkShadowContainer.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
            artworkShadowContainer.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
            artworkShadowContainer.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),

            artworkTile.topAnchor.constraint(equalTo: artworkShadowContainer.topAnchor),
            artworkTile.leadingAnchor.constraint(equalTo: artworkShadowContainer.leadingAnchor),
            artworkTile.trailingAnchor.constraint(equalTo: artworkShadowContainer.trailingAnchor),
            artworkTile.bottomAnchor.constraint(equalTo: artworkShadowContainer.bottomAnchor)
        ])
    }

    private func setupTrackInfo() {
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 25, weight: .bold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleLabel)

        formatLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold)
        )
        formatLabel.adjustsFontForContentSizeCategory = true
        formatLabel.textColor = ThemeColors.secondaryInk
        formatLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(formatLabel)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: mediaContainer.bottomAnchor, constant: 26),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),

            formatLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            formatLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            formatLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor)
        ])
    }

    private func setupScrubber() {
        scrubber.onBeginScrub = { [weak self] in
            self?.environment.playbackController.beginScrubbing()
        }
        scrubber.onPreviewScrub = { [weak self] seconds in
            self?.environment.playbackController.previewScrub(to: seconds)
        }
        scrubber.onEndScrub = { [weak self] seconds in
            self?.environment.playbackController.endScrubbing(at: seconds)
        }
        scrubber.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrubber)

        elapsedLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        elapsedLabel.textColor = ThemeColors.secondaryInk
        elapsedLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(elapsedLabel)

        remainingLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        remainingLabel.textColor = ThemeColors.secondaryInk
        remainingLabel.textAlignment = .right
        remainingLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(remainingLabel)

        NSLayoutConstraint.activate([
            scrubber.topAnchor.constraint(equalTo: formatLabel.bottomAnchor, constant: 14),
            scrubber.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            scrubber.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),

            elapsedLabel.topAnchor.constraint(equalTo: scrubber.bottomAnchor, constant: -2),
            elapsedLabel.leadingAnchor.constraint(equalTo: scrubber.leadingAnchor),

            remainingLabel.topAnchor.constraint(equalTo: elapsedLabel.topAnchor),
            remainingLabel.trailingAnchor.constraint(equalTo: scrubber.trailingAnchor)
        ])
    }

    private func setupTransport() {
        let skipConfig = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
        skipBackButton.setImage(UIImage(systemName: "gobackward.15", withConfiguration: skipConfig), for: .normal)
        skipBackButton.tintColor = ThemeColors.primaryInk
        skipBackButton.accessibilityLabel = "Skip Back 15 Seconds"
        skipBackButton.addAction(UIAction { [weak self] _ in
            self?.environment.playbackController.skipBackward(seconds: 15)
        }, for: .touchUpInside)

        playPauseButton.tintColor = ThemeColors.primaryInk
        playPauseButton.addAction(UIAction { [weak self] _ in
            self?.environment.playbackController.togglePlayPause()
        }, for: .touchUpInside)

        skipForwardButton.setImage(UIImage(systemName: "goforward.30", withConfiguration: skipConfig), for: .normal)
        skipForwardButton.tintColor = ThemeColors.primaryInk
        skipForwardButton.accessibilityLabel = "Skip Forward 30 Seconds"
        skipForwardButton.addAction(UIAction { [weak self] _ in
            self?.environment.playbackController.skipForward(seconds: 30)
        }, for: .touchUpInside)

        let transportStack = UIStackView(arrangedSubviews: [skipBackButton, playPauseButton, skipForwardButton])
        transportStack.axis = .horizontal
        transportStack.alignment = .center
        transportStack.spacing = 34
        transportStack.translatesAutoresizingMaskIntoConstraints = false
        self.transportStack = transportStack
        view.addSubview(transportStack)

        NSLayoutConstraint.activate([
            skipBackButton.widthAnchor.constraint(equalToConstant: 56),
            skipBackButton.heightAnchor.constraint(equalToConstant: 56),
            playPauseButton.widthAnchor.constraint(equalToConstant: 68),
            playPauseButton.heightAnchor.constraint(equalToConstant: 68),
            skipForwardButton.widthAnchor.constraint(equalToConstant: 56),
            skipForwardButton.heightAnchor.constraint(equalToConstant: 56),

            transportStack.topAnchor.constraint(equalTo: elapsedLabel.bottomAnchor, constant: 18),
            transportStack.centerXAnchor.constraint(equalTo: view.centerXAnchor)
        ])
    }

    private func setupToolbar() {
        toolbarView.onSpeedTap = { [weak self] in
            self?.presentSpeedPopover()
        }
        toolbarView.onUpNextTap = { [weak self] in
            self?.presentUpNextSheet()
        }
        toolbarView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(toolbarView)

        NSLayoutConstraint.activate([
            toolbarView.topAnchor.constraint(greaterThanOrEqualTo: transportStack.bottomAnchor, constant: 16),
            toolbarView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            toolbarView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            toolbarView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
        ])
    }

    // MARK: - Rendering

    private func render(
        item: MediaItemRecord,
        isPlaying: Bool,
        position: Double,
        duration: Double,
        rate: Double
    ) {
        artworkTile.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: false,
            loader: environment.artworkLoader
        )
        updateAmbientGlow(for: item.artworkFile)

        titleLabel.text = item.title
        formatLabel.text = item.format

        scrubber.duration = duration
        let progress = duration > 0 ? position / duration : 0
        scrubber.setProgress(progress)

        elapsedLabel.text = DurationFormatter.formatClock(position)
        remainingLabel.text = DurationFormatter.formatNegativeRemaining(max(0, duration - position))

        let playConfig = UIImage.SymbolConfiguration(pointSize: 40, weight: .bold)
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        playPauseButton.setImage(UIImage(systemName: symbol, withConfiguration: playConfig), for: .normal)
        playPauseButton.accessibilityLabel = isPlaying ? "Pause" : "Play"

        toolbarView.setSpeed(rate)
        updateMoreMenu(for: item)
    }

    private func updateAmbientGlow(for artworkFile: String?) {
        guard currentGlowArtworkFile != artworkFile else { return }
        currentGlowArtworkFile = artworkFile
        glowLoadTask?.cancel()

        guard let artworkFile else {
            glowImageView.image = nil
            glowImageView.isHidden = true
            glowBlurView.isHidden = true
            return
        }

        glowImageView.isHidden = false
        glowBlurView.isHidden = false

        if let cached = environment.artworkLoader.cachedImage(for: artworkFile) {
            glowImageView.image = cached
            return
        }

        glowLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let image = await self.environment.artworkLoader.loadImage(for: artworkFile)
            guard !Task.isCancelled, self.currentGlowArtworkFile == artworkFile else { return }
            self.glowImageView.image = image
            let hasImage = (image != nil)
            self.glowImageView.isHidden = !hasImage
            self.glowBlurView.isHidden = !hasImage
        }
    }

    private func updateMoreMenu(for item: MediaItemRecord) {
        if let last = lastMenuState, last.0 == item.id && last.1 == item.isPlayed {
            return
        }
        lastMenuState = (item.id, item.isPlayed)

        let togglePlayedTitle = item.isPlayed ? "Mark as Unplayed" : "Mark as Played"
        let togglePlayedSymbol = item.isPlayed ? "circle" : "checkmark.circle"

        let markPlayedAction = UIAction(
            title: togglePlayedTitle,
            image: UIImage(systemName: togglePlayedSymbol)
        ) { [weak self] _ in
            guard let self else { return }
            let newPlayed = !item.isPlayed
            Task { @MainActor in
                await self.environment.playbackController.setCurrentItemPlayed(newPlayed)
            }
        }

        let deleteAction = UIAction(
            title: "Delete",
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.libraryStore.deleteItem(id: item.id)
                self.dismiss(animated: true)
            }
        }

        moreButton.menu = UIMenu(children: [markPlayedAction, deleteAction])
    }

    // MARK: - Popover & Sheet Presentations

    private func presentSpeedPopover() {
        guard presentedViewController == nil else { return }
        let popoverVC = SpeedPopoverViewController(playbackController: environment.playbackController)
        popoverVC.onDismiss = { [weak self] in
            self?.toolbarView.isSpeedActive = false
        }
        popoverVC.modalPresentationStyle = .popover
        if let popover = popoverVC.popoverPresentationController {
            popover.sourceView = toolbarView.speedButton
            popover.sourceRect = toolbarView.speedButton.bounds
            popover.permittedArrowDirections = .down
            popover.delegate = self
        }
        toolbarView.isSpeedActive = true
        present(popoverVC, animated: true)
    }

    private func presentUpNextSheet() {
        guard presentedViewController == nil else { return }
        let upNextVC = UpNextViewController(environment: environment)
        upNextVC.onSelectEntry = { [weak self, weak upNextVC] entry in
            guard let self else { return }
            Task { @MainActor in
                await self.environment.queueStore.remove(entryID: entry.entryID)
                self.environment.playbackController.loadAndPlay(entry.item)
                upNextVC?.dismiss(animated: true)
            }
        }
        upNextVC.modalPresentationStyle = .pageSheet
        if let sheet = upNextVC.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }
        present(upNextVC, animated: true)
    }
}

extension PlayerViewController: UIPopoverPresentationControllerDelegate {
    func adaptivePresentationStyle(
        for controller: UIPresentationController,
        traitCollection: UITraitCollection
    ) -> UIModalPresentationStyle {
        .none
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        toolbarView.isSpeedActive = false
    }
}
