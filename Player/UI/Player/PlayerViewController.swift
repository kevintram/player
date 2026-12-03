import AVFoundation
import AVKit
import CoreImage
import UIKit

final class PlayerViewController: UIViewController {
    // Use software rendering on a tiny downsampled image so background track auto-advance
    // never submits a forbidden Metal GPU command while the screen is locked.
    private nonisolated static let ambientCIContext = CIContext(options: [.useSoftwareRenderer: true])

    private let environment: AppEnvironment

    private let glowImageView = UIImageView()
    private let dismissButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let dismissButton = UIButton(type: .system)
    private let moreButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let moreButton = UIButton(type: .system)

    let mediaContainer = UIView()
    private let artworkShadowContainer = UIView()
    private let artworkTile = ArtworkTileView(cornerRadius: 24)
    private let videoView = VideoView()
    private let pipButtonGlass = GlassFactory.makeGlassView(style: .clear, cornerRadius: 16, interactive: true)
    private let pipButton = UIButton(type: .system)

    private var audioPreferredWidthConstraint: NSLayoutConstraint?
    private var audioMaxWidthConstraint: NSLayoutConstraint?
    private var videoWidthConstraint: NSLayoutConstraint?
    private var audioAspectConstraint: NSLayoutConstraint?
    private var videoAspectConstraint: NSLayoutConstraint?

    private let titleLabel = UILabel()
    private let formatLabel = UILabel()
    private let scrubber = ScrubberControl()
    private let elapsedLabel = UILabel()
    private let remainingLabel = UILabel()

    private let skipBackButton = UIButton(type: .system)
    private let playPauseButton = UIButton(type: .system)
    private let skipForwardButton = UIButton(type: .system)
    let toolbarView = PlayerToolbarView()
    private let routePickerView = AVRoutePickerView()

    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var pipActiveObservation: NSKeyValueObservation?
    private var isPiPStartingOrActive = false
    private var currentGlowArtworkFile: String?
    private var glowLoadTask: Task<Void, Never>?
    private var lastMenuState: (UUID, Bool)?
    private var lastRenderedIsVideo: Bool?
    private var isAppInBackground = false
    private var transportStack: UIStackView!

    var onPiPStateChanged: ((PlayerViewController, Bool) -> Void)?
    var onRestoreFromPiP: ((PlayerViewController, @escaping (Bool) -> Void) -> Void)?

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
        setupPictureInPicture()

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateAmbientGlowOpacity()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !isAppInBackground && environment.playbackController.currentItem?.isVideo == true {
            videoView.attach(player: environment.playbackController.player)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Detach only after dismissal actually completes (not during cancelled swipe-down) and PiP isn't active.
        if (isBeingDismissed || presentingViewController == nil) && !isPiPStartingOrActive {
            videoView.detachPlayer()
        }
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

    // MARK: - Background / Foreground Video Handoff (KEV-928)

    func handleDidEnterBackground() {
        isAppInBackground = true
        glowLoadTask?.cancel()
        glowLoadTask = nil
        // Keep video playing as audio unless the user explicitly started PiP or AirPlay video is active.
        let isExternalVideo = environment.playbackController.player.isExternalPlaybackActive
        if !isPiPStartingOrActive && !isExternalVideo {
            videoView.detachPlayer()
        }
    }

    func handleWillEnterForeground() {
        isAppInBackground = false
        if (view.window != nil || isPiPStartingOrActive),
           environment.playbackController.currentItem?.isVideo == true {
            videoView.attach(player: environment.playbackController.player)
        }
        if let artworkFile = environment.playbackController.currentItem?.artworkFile,
           currentGlowArtworkFile != artworkFile || glowImageView.image == nil {
            currentGlowArtworkFile = nil
            updateAmbientGlow(for: artworkFile)
        }
    }

    func stopPictureInPictureIfNeeded() {
        if pipController?.isPictureInPictureActive == true {
            pipController?.stopPictureInPicture()
        } else if isPiPStartingOrActive {
            isPiPStartingOrActive = false
            onPiPStateChanged?(self, false)
        }
    }

    // MARK: - Setup

    private func setupAmbientGlow() {
        glowImageView.contentMode = .scaleAspectFill
        glowImageView.clipsToBounds = true
        glowImageView.isUserInteractionEnabled = false
        glowImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(glowImageView)
        updateAmbientGlowOpacity()

        let fadeMask = CAGradientLayer()
        fadeMask.colors = [
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.72).cgColor,
            UIColor.black.withAlphaComponent(0.22).cgColor,
            UIColor.clear.cgColor
        ]
        fadeMask.locations = [0, 0.34, 0.66, 0.96]
        glowImageView.layer.mask = fadeMask

        NSLayoutConstraint.activate([
            glowImageView.topAnchor.constraint(equalTo: view.topAnchor),
            glowImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            glowImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            glowImageView.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.78)
        ])
    }

    private func updateAmbientGlowOpacity() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        glowImageView.alpha = isDark ? 0.38 : 0.28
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

        videoView.isHidden = true
        videoView.translatesAutoresizingMaskIntoConstraints = false
        mediaContainer.addSubview(videoView)

        pipButtonGlass.isHidden = true
        pipButtonGlass.translatesAutoresizingMaskIntoConstraints = false
        videoView.addSubview(pipButtonGlass)

        let pipConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        pipButton.setImage(UIImage(systemName: "pip.enter", withConfiguration: pipConfig), for: .normal)
        pipButton.tintColor = .white
        pipButton.accessibilityLabel = "Picture in Picture"
        pipButton.addAction(UIAction { [weak self] _ in
            self?.togglePictureInPicture()
        }, for: .touchUpInside)
        pipButton.translatesAutoresizingMaskIntoConstraints = false
        pipButtonGlass.contentView.addSubview(pipButton)

        let audioPreferredW = mediaContainer.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -76)
        audioPreferredW.priority = .defaultHigh
        let audioMaxW = mediaContainer.widthAnchor.constraint(lessThanOrEqualToConstant: 320)
        let audioAspect = mediaContainer.heightAnchor.constraint(equalTo: mediaContainer.widthAnchor, multiplier: 1.0)
        audioAspect.priority = UILayoutPriority(999)

        let videoW = mediaContainer.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -32)
        videoW.priority = UILayoutPriority(999)
        let videoAspect = mediaContainer.heightAnchor.constraint(equalTo: mediaContainer.widthAnchor, multiplier: 9.0 / 16.0)
        videoAspect.priority = UILayoutPriority(999)

        audioPreferredWidthConstraint = audioPreferredW
        audioMaxWidthConstraint = audioMaxW
        audioAspectConstraint = audioAspect
        videoWidthConstraint = videoW
        videoAspectConstraint = videoAspect

        NSLayoutConstraint.activate([
            mediaContainer.topAnchor.constraint(equalTo: dismissButtonGlass.bottomAnchor, constant: 20),
            mediaContainer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            mediaContainer.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
            mediaContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            audioPreferredW,
            audioMaxW,
            audioAspect,

            artworkShadowContainer.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
            artworkShadowContainer.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
            artworkShadowContainer.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
            artworkShadowContainer.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),

            artworkTile.topAnchor.constraint(equalTo: artworkShadowContainer.topAnchor),
            artworkTile.leadingAnchor.constraint(equalTo: artworkShadowContainer.leadingAnchor),
            artworkTile.trailingAnchor.constraint(equalTo: artworkShadowContainer.trailingAnchor),
            artworkTile.bottomAnchor.constraint(equalTo: artworkShadowContainer.bottomAnchor),

            videoView.topAnchor.constraint(equalTo: mediaContainer.topAnchor),
            videoView.leadingAnchor.constraint(equalTo: mediaContainer.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: mediaContainer.trailingAnchor),
            videoView.bottomAnchor.constraint(equalTo: mediaContainer.bottomAnchor),

            pipButtonGlass.topAnchor.constraint(equalTo: videoView.topAnchor, constant: 10),
            pipButtonGlass.leadingAnchor.constraint(equalTo: videoView.leadingAnchor, constant: 10),
            pipButtonGlass.widthAnchor.constraint(equalToConstant: 36),
            pipButtonGlass.heightAnchor.constraint(equalToConstant: 32),

            pipButton.topAnchor.constraint(equalTo: pipButtonGlass.contentView.topAnchor),
            pipButton.leadingAnchor.constraint(equalTo: pipButtonGlass.contentView.leadingAnchor),
            pipButton.trailingAnchor.constraint(equalTo: pipButtonGlass.contentView.trailingAnchor),
            pipButton.bottomAnchor.constraint(equalTo: pipButtonGlass.contentView.bottomAnchor)
        ])
    }

    private func setupPictureInPicture() {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(playerLayer: videoView.playerLayer)
        controller?.canStartPictureInPictureAutomaticallyFromInline = false
        controller?.delegate = self
        self.pipController = controller

        pipPossibleObservation = controller?.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updatePiPButtonState()
            }
        }
        pipActiveObservation = controller?.observe(\.isPictureInPictureActive, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.updatePiPButtonState()
            }
        }
        updatePiPButtonState()
    }

    private func updatePiPButtonState() {
        guard let pipController else {
            pipButton.isEnabled = false
            pipButtonGlass.alpha = 0.45
            return
        }
        let isActive = pipController.isPictureInPictureActive
        let canToggle = isActive || pipController.isPictureInPicturePossible
        pipButton.isEnabled = canToggle
        pipButtonGlass.alpha = canToggle ? 1.0 : 0.45
        let pipConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let symbol = isActive ? "pip.exit" : "pip.enter"
        pipButton.setImage(UIImage(systemName: symbol, withConfiguration: pipConfig), for: .normal)
        pipButton.accessibilityLabel = isActive ? "Exit Picture in Picture" : "Picture in Picture"
    }

    private func togglePictureInPicture() {
        guard let pipController else { return }
        if pipController.isPictureInPictureActive {
            pipController.stopPictureInPicture()
        } else if pipController.isPictureInPicturePossible {
            isPiPStartingOrActive = true
            pipController.startPictureInPicture()
        }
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
        routePickerView.tintColor = ThemeColors.primaryInk
        routePickerView.activeTintColor = .systemBlue
        routePickerView.accessibilityLabel = "AirPlay"
        toolbarView.installAirPlayPicker(routePickerView)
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
        updateMediaPresentation(isVideo: item.isVideo, artworkFile: item.artworkFile)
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

    private func updateMediaPresentation(isVideo: Bool, artworkFile: String?) {
        if lastRenderedIsVideo != isVideo {
            lastRenderedIsVideo = isVideo
            routePickerView.prioritizesVideoDevices = isVideo
            artworkShadowContainer.isHidden = isVideo
            videoView.isHidden = !isVideo
            pipButtonGlass.isHidden = !(isVideo && AVPictureInPictureController.isPictureInPictureSupported())

            audioPreferredWidthConstraint?.isActive = !isVideo
            audioMaxWidthConstraint?.isActive = !isVideo
            audioAspectConstraint?.isActive = !isVideo
            videoWidthConstraint?.isActive = isVideo
            videoAspectConstraint?.isActive = isVideo
        }

        if isVideo {
            if !isAppInBackground {
                videoView.attach(player: environment.playbackController.player)
            }
        } else {
            stopPictureInPictureIfNeeded()
            videoView.detachPlayer()
            artworkTile.configure(
                artworkFile: artworkFile,
                isVideo: false,
                showsVideoBadge: false,
                loader: environment.artworkLoader
            )
        }
    }

    private func updateAmbientGlow(for artworkFile: String?) {
        guard !isAppInBackground else { return }
        guard currentGlowArtworkFile != artworkFile else { return }
        currentGlowArtworkFile = artworkFile
        glowLoadTask?.cancel()

        guard let artworkFile else {
            glowImageView.image = nil
            glowImageView.isHidden = true
            return
        }

        glowLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let sourceImage: UIImage?
            if let cached = self.environment.artworkLoader.cachedImage(for: artworkFile) {
                sourceImage = cached
            } else {
                sourceImage = await self.environment.artworkLoader.loadImage(for: artworkFile)
            }
            guard !Task.isCancelled, self.currentGlowArtworkFile == artworkFile else { return }
            guard let sourceImage else {
                self.glowImageView.image = nil
                self.glowImageView.isHidden = true
                return
            }

            let blurred = await Task.detached(priority: .userInitiated) {
                Self.makeBlurredAmbientImage(from: sourceImage)
            }.value
            guard !Task.isCancelled, self.currentGlowArtworkFile == artworkFile else { return }
            self.glowImageView.image = blurred
            self.glowImageView.isHidden = (blurred == nil)
        }
    }

    private nonisolated static func makeBlurredAmbientImage(from image: UIImage) -> UIImage? {
        guard let ciImage = CIImage(image: image) else { return nil }
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }

        // Downsample before Gaussian blur so ambient glow is silky smooth and near-zero cost.
        let targetSide: CGFloat = 96
        let scale = min(targetSide / extent.width, targetSide / extent.height, 1.0)
        let scaled = ciImage
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .clampedToExtent()
        let blur = CIFilter(name: "CIGaussianBlur")
        blur?.setValue(scaled, forKey: kCIInputImageKey)
        blur?.setValue(18.0, forKey: kCIInputRadiusKey)

        let cropRect = CGRect(
            x: 0,
            y: 0,
            width: max(1, floor(extent.width * scale)),
            height: max(1, floor(extent.height * scale))
        ).integral
        guard let output = blur?.outputImage?.cropped(to: cropRect),
              let rendered = ambientCIContext.createCGImage(output, from: cropRect) else {
            return nil
        }
        return UIImage(cgImage: rendered, scale: 1, orientation: image.imageOrientation)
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

extension PlayerViewController: AVPictureInPictureControllerDelegate {
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated {
            isPiPStartingOrActive = true
            onPiPStateChanged?(self, true)
            updatePiPButtonState()
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: any Error
    ) {
        MainActor.assumeIsolated {
            isPiPStartingOrActive = false
            onPiPStateChanged?(self, false)
            updatePiPButtonState()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        MainActor.assumeIsolated {
            isPiPStartingOrActive = false
            onPiPStateChanged?(self, false)
            updatePiPButtonState()
            if !isAppInBackground && view.window != nil && environment.playbackController.currentItem?.isVideo == true {
                videoView.attach(player: environment.playbackController.player)
            } else if view.window == nil {
                videoView.detachPlayer()
            }
        }
    }

    nonisolated func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        nonisolated(unsafe) let completion = completionHandler
        MainActor.assumeIsolated {
            if let onRestoreFromPiP {
                onRestoreFromPiP(self, completion)
            } else {
                completion(true)
            }
        }
    }
}
