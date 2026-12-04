import AVFoundation
import AVKit
import CoreImage
import UIKit

final class PlayerViewController: UIViewController {
    // Use software rendering on a tiny downsampled image so background track auto-advance
    // never submits a forbidden Metal GPU command while the screen is locked.
    private nonisolated static let ambientCIContext = CIContext(options: [.useSoftwareRenderer: true])
    private static let playButtonIcon = UIImage(
        systemName: "play.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .bold)
    )
    private static let pauseButtonIcon = UIImage(
        systemName: "pause.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .bold)
    )
    private static let pipEnterIcon = UIImage(
        systemName: "pip.enter",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    )
    private static let pipExitIcon = UIImage(
        systemName: "pip.exit",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
    )

    private let environment: AppEnvironment

    private let backdropBaseGradient = CAGradientLayer()
    private let backdropImageView = UIImageView()
    private let backdropScrimGradient = CAGradientLayer()
    private let dismissButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let dismissButton = UIButton(type: .system)
    private let moreButtonGlass = GlassFactory.makeGlassView(style: .regular, cornerRadius: 20, interactive: true)
    private let moreButton = UIButton(type: .system)

    let mediaContainer = UIView()
    let artworkShadowContainer = RoundedShadowContainerView(cornerRadius: 24)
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

    internal let skipBackButton = TransportControlButton()
    internal let playPauseButton = TransportControlButton()
    internal let skipForwardButton = TransportControlButton()
    let toolbarView = PlayerToolbarView()
    private var routePickerView: AVRoutePickerView?

    private var pipController: AVPictureInPictureController?
    private var pipPossibleObservation: NSKeyValueObservation?
    private var pipActiveObservation: NSKeyValueObservation?
    private var isPiPStartingOrActive = false
    private var currentGlowArtworkFile: String?
    private var glowLoadTask: Task<Void, Never>?
    private var lastMenuState: (UUID, Bool)?
    private var lastRenderedItemID: UUID?
    private var lastRenderedTitle: String?
    private var lastRenderedFormat: String?
    private var lastRenderedArtworkFile: String?
    private var lastRenderedIsVideo: Bool?
    private var lastRenderedIsPlaying: Bool?
    private var lastDisplayedElapsedSecond: Int?
    private var lastDisplayedRemainingSecond: Int?
    private var lastRenderedRate: Double?
    private var lastPiPIsActive: Bool?
    private var isAppInBackground = false
    private var isPlayerVisible = false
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

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .lightContent
    }

    func allowsInteractiveDismiss(at locationInView: CGPoint) -> Bool {
        let scrubberFrame = scrubber.convert(scrubber.bounds, to: view).insetBy(dx: -12, dy: -16)
        return !scrubberFrame.contains(locationInView)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Like Apple Podcasts, the full Player always presents crisp light controls & glass
        // over a full-bleed artwork-tinted dark backdrop regardless of Library appearance.
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = UIColor(white: 0.11, alpha: 1)
        setupAmbientBackdrop()
        setupTopBar()
        setupMediaArea()
        setupTrackInfo()
        setupScrubber()
        setupTransport()
        setupToolbar()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        setNeedsUpdateProperties()
        updatePropertiesIfNeeded()
        isPlayerVisible = true
        if !isAppInBackground {
            if environment.playbackController.currentItem?.isVideo == true {
                videoView.attach(player: environment.playbackController.player)
            }
            refreshAmbientBackdropIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isPlayerVisible = true
        installAirPlayPickerIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        isPlayerVisible = false
        let isDismissed = isBeingDismissed || presentingViewController == nil
        if isDismissed {
            resetTransportButtonAnimations()
        }
        // Detach only after dismissal actually completes (not during cancelled swipe-down) and PiP isn't active.
        if isDismissed && !isPiPStartingOrActive {
            if glowLoadTask != nil {
                glowLoadTask?.cancel()
                glowLoadTask = nil
                currentGlowArtworkFile = nil
            }
            videoView.detachPlayer()
        }
    }

    private func resetTransportButtonAnimations() {
        skipBackButton.resetTransientAnimations()
        playPauseButton.resetTransientAnimations()
        skipForwardButton.resetTransientAnimations()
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
        resetTransportButtonAnimations()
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
        if view.window != nil {
            refreshAmbientBackdropIfNeeded()
        }
    }

    private func refreshAmbientBackdropIfNeeded() {
        let artworkFile = environment.playbackController.currentItem?.artworkFile
        if currentGlowArtworkFile != artworkFile {
            updateAmbientBackdrop(for: artworkFile)
        } else if let artworkFile, backdropImageView.image == nil, glowLoadTask == nil {
            currentGlowArtworkFile = nil
            updateAmbientBackdrop(for: artworkFile)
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

    private func setupAmbientBackdrop() {
        backdropBaseGradient.colors = [
            UIColor(white: 0.20, alpha: 1).cgColor,
            UIColor(white: 0.12, alpha: 1).cgColor,
            UIColor(white: 0.08, alpha: 1).cgColor
        ]
        backdropBaseGradient.locations = [0, 0.55, 1.0]
        view.layer.addSublayer(backdropBaseGradient)

        backdropImageView.contentMode = .scaleAspectFill
        backdropImageView.clipsToBounds = true
        backdropImageView.isUserInteractionEnabled = false
        backdropImageView.alpha = 0
        backdropImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropImageView)

        backdropScrimGradient.locations = [0, 0.52, 1.0]
        applyBackdropScrim(luminance: 0.45)
        view.layer.addSublayer(backdropScrimGradient)

        NSLayoutConstraint.activate([
            backdropImageView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropImageView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropImageView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropImageView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func applyBackdropScrim(luminance: CGFloat) {
        let clamped = min(max(luminance, 0), 1)
        // Adaptive darkening keeps white controls crisp on bright artwork while keeping
        // deep artwork rich and vibrant like Apple Podcasts.
        let topAlpha = 0.22 + clamped * 0.34
        let midAlpha = 0.34 + clamped * 0.34
        let bottomAlpha = 0.52 + clamped * 0.28
        backdropScrimGradient.colors = [
            UIColor.black.withAlphaComponent(topAlpha).cgColor,
            UIColor.black.withAlphaComponent(midAlpha).cgColor,
            UIColor.black.withAlphaComponent(bottomAlpha).cgColor
        ]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropBaseGradient.frame = view.bounds
        backdropScrimGradient.frame = view.bounds
        CATransaction.commit()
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

        pipButton.setImage(Self.pipEnterIcon, for: .normal)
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

    private func setupPictureInPictureIfNeeded() {
        guard pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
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

    private func installAirPlayPickerIfNeeded() {
        guard routePickerView == nil else { return }
        let picker = AVRoutePickerView()
        picker.tintColor = ThemeColors.primaryInk
        picker.activeTintColor = .systemBlue
        picker.accessibilityLabel = "AirPlay"
        picker.prioritizesVideoDevices = environment.playbackController.currentItem?.isVideo ?? false
        routePickerView = picker
        toolbarView.installAirPlayPicker(picker)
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
        if lastPiPIsActive != isActive {
            lastPiPIsActive = isActive
            pipButton.setImage(isActive ? Self.pipExitIcon : Self.pipEnterIcon, for: .normal)
            pipButton.accessibilityLabel = isActive ? "Exit Picture in Picture" : "Picture in Picture"
        }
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
        skipBackButton.setImage(UIImage(systemName: "gobackward.15", withConfiguration: skipConfig), animated: false)
        skipBackButton.tintColor = ThemeColors.primaryInk
        skipBackButton.accessibilityLabel = "Skip Back 15 Seconds"
        skipBackButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.skipBackButton.triggerSkipSpin(.counterClockwise)
            self.environment.playbackController.skipBackward(seconds: 15)
        }, for: .touchUpInside)

        playPauseButton.tintColor = ThemeColors.primaryInk
        playPauseButton.addAction(UIAction { [weak self] _ in
            self?.environment.playbackController.togglePlayPause()
        }, for: .touchUpInside)

        skipForwardButton.setImage(UIImage(systemName: "goforward.30", withConfiguration: skipConfig), animated: false)
        skipForwardButton.tintColor = ThemeColors.primaryInk
        skipForwardButton.accessibilityLabel = "Skip Forward 30 Seconds"
        skipForwardButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.skipForwardButton.triggerSkipSpin(.clockwise)
            self.environment.playbackController.skipForward(seconds: 30)
        }, for: .touchUpInside)

        let transportStack = UIStackView(arrangedSubviews: [skipBackButton, playPauseButton, skipForwardButton])
        transportStack.axis = .horizontal
        transportStack.alignment = .center
        transportStack.spacing = 34
        transportStack.clipsToBounds = false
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
        toolbarView.onAirPlayFallbackTap = { [weak self] in
            guard let self else { return }
            self.installAirPlayPickerIfNeeded()
            if let button = self.routePickerView?.subviews.compactMap({ $0 as? UIButton }).first {
                button.sendActions(for: .touchUpInside)
            }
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
        let trackOrMediaChanged = lastRenderedItemID != item.id
            || lastRenderedIsVideo != item.isVideo
            || lastRenderedArtworkFile != item.artworkFile
        if trackOrMediaChanged {
            lastRenderedItemID = item.id
            lastRenderedArtworkFile = item.artworkFile
            updateMediaPresentation(isVideo: item.isVideo, artworkFile: item.artworkFile)
            updateAmbientBackdrop(for: item.artworkFile)
        }

        if lastRenderedTitle != item.title {
            lastRenderedTitle = item.title
            titleLabel.text = item.title
        }
        if lastRenderedFormat != item.format {
            lastRenderedFormat = item.format
            formatLabel.text = item.format
        }

        scrubber.duration = duration
        let progress = duration > 0 ? position / duration : 0
        scrubber.setProgress(progress)

        let elapsedSecond = DurationFormatter.clampedSeconds(position)
        if lastDisplayedElapsedSecond != elapsedSecond {
            lastDisplayedElapsedSecond = elapsedSecond
            elapsedLabel.text = DurationFormatter.formatClock(clampedSeconds: elapsedSecond)
        }

        let remainingSecond = DurationFormatter.clampedSeconds(max(0, duration - position))
        if lastDisplayedRemainingSecond != remainingSecond {
            lastDisplayedRemainingSecond = remainingSecond
            remainingLabel.text = DurationFormatter.formatNegativeRemaining(clampedSeconds: remainingSecond)
        }

        if lastRenderedIsPlaying != isPlaying {
            let shouldAnimate = lastRenderedIsPlaying != nil && isPlayerVisible && !isAppInBackground
            lastRenderedIsPlaying = isPlaying
            playPauseButton.setImage(
                isPlaying ? Self.pauseButtonIcon : Self.playButtonIcon,
                animated: shouldAnimate
            )
            playPauseButton.accessibilityLabel = isPlaying ? "Pause" : "Play"
        }

        if lastRenderedRate != rate {
            lastRenderedRate = rate
            toolbarView.setSpeed(rate)
        }
        updateMoreMenu(for: item)
    }

    private func updateMediaPresentation(isVideo: Bool, artworkFile: String?) {
        if lastRenderedIsVideo != isVideo {
            lastRenderedIsVideo = isVideo
            routePickerView?.prioritizesVideoDevices = isVideo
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
            setupPictureInPictureIfNeeded()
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
                bucket: .large,
                loader: environment.artworkLoader
            )
        }
    }

    private func updateAmbientBackdrop(for artworkFile: String?) {
        guard !isAppInBackground else { return }
        guard currentGlowArtworkFile != artworkFile else { return }
        currentGlowArtworkFile = artworkFile
        glowLoadTask?.cancel()
        glowLoadTask = nil

        guard let artworkFile else {
            applyBackdropScrim(luminance: 0.25)
            UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState]) {
                self.backdropImageView.alpha = 0
            } completion: { _ in
                if self.currentGlowArtworkFile == nil {
                    self.backdropImageView.image = nil
                }
            }
            return
        }

        if let cached = environment.artworkLoader.cachedBackdrop(for: artworkFile) {
            applyBackdropScrim(luminance: cached.luminance)
            if view.window == nil {
                backdropImageView.layer.removeAllAnimations()
                backdropImageView.image = cached.image
                backdropImageView.alpha = 1
            } else {
                UIView.transition(
                    with: backdropImageView,
                    duration: 0.25,
                    options: [.transitionCrossDissolve, .beginFromCurrentState]
                ) {
                    self.backdropImageView.image = cached.image
                    self.backdropImageView.alpha = 1
                }
            }
            return
        }

        if view.window == nil {
            backdropImageView.layer.removeAllAnimations()
            backdropImageView.image = nil
            backdropImageView.alpha = 0
        }

        glowLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let sourceImage: UIImage?
            if let cachedThumb = self.environment.artworkLoader.cachedImage(for: artworkFile, bucket: .thumbnail) {
                sourceImage = cachedThumb
            } else if let cachedLarge = self.environment.artworkLoader.cachedImage(for: artworkFile, bucket: .large) {
                sourceImage = cachedLarge
            } else {
                sourceImage = await self.environment.artworkLoader.loadImage(for: artworkFile, bucket: .thumbnail)
            }
            guard !Task.isCancelled, self.currentGlowArtworkFile == artworkFile else { return }
            guard let sourceImage else {
                self.backdropImageView.image = nil
                self.backdropImageView.alpha = 0
                return
            }

            let rendered = await Task.detached(priority: .userInitiated) {
                Self.makeBackdrop(from: sourceImage)
            }.value
            guard !Task.isCancelled, self.currentGlowArtworkFile == artworkFile else { return }
            guard let rendered else {
                self.backdropImageView.image = nil
                self.backdropImageView.alpha = 0
                return
            }

            self.environment.artworkLoader.storeBackdrop(rendered, for: artworkFile)
            self.applyBackdropScrim(luminance: rendered.luminance)
            UIView.transition(
                with: self.backdropImageView,
                duration: 0.32,
                options: [.transitionCrossDissolve, .beginFromCurrentState]
            ) {
                self.backdropImageView.image = rendered.image
                self.backdropImageView.alpha = 1
            }
        }
    }

    nonisolated static func makeBackdrop(from image: UIImage) -> ArtworkLoader.AmbientBackdrop? {
        PerformanceSignposts.measure(PerformanceSignposts.backdropRender) {
            guard var ciImage = CIImage(image: image) else { return nil }
            let rawExtent = ciImage.extent
            guard !rawExtent.isEmpty, !rawExtent.isInfinite, rawExtent.width > 0, rawExtent.height > 0 else {
                return nil
            }
            if rawExtent.origin != .zero {
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(translationX: -rawExtent.origin.x, y: -rawExtent.origin.y)
                )
            }

            // Clamp before scaling to prevent transparent black edge bleed, then crop to a valid
            // >= 1px integer rect before measuring average luminance and applying Gaussian blur.
            let targetSide: CGFloat = 96
            let scale = min(targetSide / rawExtent.width, targetSide / rawExtent.height, 1.0)
            let targetWidth = max(1, floor(rawExtent.width * scale))
            let targetHeight = max(1, floor(rawExtent.height * scale))
            let cropRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
            let scaleX = targetWidth / rawExtent.width
            let scaleY = targetHeight / rawExtent.height

            let downsampled = ciImage
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: cropRect)
            let luminance = averageLuminance(of: downsampled)

            let clamped = downsampled.clampedToExtent()

            let colorAdjusted: CIImage
            if let controls = CIFilter(name: "CIColorControls") {
                controls.setValue(clamped, forKey: kCIInputImageKey)
                controls.setValue(1.32, forKey: kCIInputSaturationKey)
                controls.setValue(-0.04, forKey: kCIInputBrightnessKey)
                controls.setValue(1.06, forKey: kCIInputContrastKey)
                colorAdjusted = controls.outputImage ?? clamped
            } else {
                colorAdjusted = clamped
            }

            let blur = CIFilter(name: "CIGaussianBlur")
            blur?.setValue(colorAdjusted, forKey: kCIInputImageKey)
            blur?.setValue(24.0, forKey: kCIInputRadiusKey)

            guard let output = blur?.outputImage?.cropped(to: cropRect),
                  let rendered = ambientCIContext.createCGImage(output, from: cropRect) else {
                return nil
            }
            let uiImage = UIImage(cgImage: rendered, scale: 1, orientation: image.imageOrientation)
            return ArtworkLoader.AmbientBackdrop(image: uiImage, luminance: luminance)
        }
    }

    private nonisolated static func averageLuminance(of ciImage: CIImage) -> CGFloat {
        let extent = ciImage.extent
        guard let filter = CIFilter(name: "CIAreaAverage") else { return 0.45 }
        filter.setValue(ciImage, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return 0.45 }

        var bitmap = [UInt8](repeating: 0, count: 4)
        ambientCIContext.render(
            output,
            toBitmap: &bitmap,
            rowBytes: 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )
        let r = CGFloat(bitmap[0]) / 255.0
        let g = CGFloat(bitmap[1]) / 255.0
        let b = CGFloat(bitmap[2]) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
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
        popoverVC.overrideUserInterfaceStyle = .dark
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
        upNextVC.overrideUserInterfaceStyle = .dark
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
            let mediumDetent = UISheetPresentationController.Detent.medium()
            let largeDetent = UISheetPresentationController.Detent.large()
            if #available(iOS 26.1, *) {
                let blurEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
                mediumDetent.backgroundEffect = blurEffect
                largeDetent.backgroundEffect = blurEffect
            }
            sheet.detents = [mediumDetent, largeDetent]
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

final class RoundedShadowContainerView: UIView {
    private let cornerRadius: CGFloat
    private var lastShadowBounds: CGRect = .zero

    init(cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != lastShadowBounds else { return }
        lastShadowBounds = bounds
        if bounds.isEmpty {
            layer.shadowPath = nil
        } else {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).cgPath
        }
    }
}
