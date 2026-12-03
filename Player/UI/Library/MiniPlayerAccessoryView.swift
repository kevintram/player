import UIKit

final class MiniPlayerAccessoryView: UIView, UIGestureRecognizerDelegate {
    private let glassView: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }()
    private let artworkView = ArtworkTileView(cornerRadius: 8)
    private let titleLabel = UILabel()
    private let playPauseButton = UIButton(type: .system)

    var onTapOpenPlayer: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        cornerConfiguration = .capsule()

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.delegate = self
        addGestureRecognizer(tap)

        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        let content = glassView.contentView

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(artworkView)

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .bold),
            maximumPointSize: 22
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityTraits = .button
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(titleLabel)

        playPauseButton.tintColor = ThemeColors.primaryInk
        playPauseButton.addAction(UIAction { [weak self] _ in
            self?.onTogglePlayPause?()
        }, for: .touchUpInside)
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(playPauseButton)

        let minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
        minHeight.priority = UILayoutPriority(999)

        NSLayoutConstraint.activate([
            minHeight,

            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            artworkView.widthAnchor.constraint(equalToConstant: 36),
            artworkView.heightAnchor.constraint(equalToConstant: 36),
            artworkView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            artworkView.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            artworkView.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 8),
            artworkView.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -8),

            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: playPauseButton.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: content.topAnchor, constant: 8),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -8),

            playPauseButton.widthAnchor.constraint(equalToConstant: 44),
            playPauseButton.heightAnchor.constraint(equalToConstant: 44),
            playPauseButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            playPauseButton.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
    }

    func configure(item: MediaItemRecord, isPlaying: Bool, loader: ArtworkLoader) {
        artworkView.configure(
            artworkFile: item.artworkFile,
            isVideo: item.isVideo,
            showsVideoBadge: false,
            loader: loader
        )
        titleLabel.text = item.title
        titleLabel.accessibilityLabel = "Now Playing: \(item.title). Open Player."

        let symbolName = isPlaying ? "pause.fill" : "play.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .bold)
        playPauseButton.setImage(UIImage(systemName: symbolName, withConfiguration: config), for: .normal)
        playPauseButton.accessibilityLabel = isPlaying ? "Pause" : "Play"
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let touchedView = touch.view, touchedView.isDescendant(of: playPauseButton) {
            return false
        }
        return true
    }

    @objc private func handleTap() {
        onTapOpenPlayer?()
    }
}
