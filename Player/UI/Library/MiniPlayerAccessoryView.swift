import UIKit

final class MiniPlayerAccessoryView: UIView, UIGestureRecognizerDelegate {
    private let artworkView = ArtworkTileView(cornerRadius: 8)
    private let titleLabel = UILabel()
    private let playPauseButton = UIButton(type: .system)

    private var artworkWidthConstraint: NSLayoutConstraint?
    private var artworkHeightConstraint: NSLayoutConstraint?
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?

    var onTapOpenPlayer: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        registerForTraitChanges([UITraitTabAccessoryEnvironment.self]) { (self: Self, _) in
            self.updateForAccessoryEnvironment()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.delegate = self
        addGestureRecognizer(tap)

        artworkView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(artworkView)

        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .bold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityTraits = .button
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        playPauseButton.tintColor = ThemeColors.primaryInk
        playPauseButton.addAction(UIAction { [weak self] _ in
            self?.onTogglePlayPause?()
        }, for: .touchUpInside)
        playPauseButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(playPauseButton)

        let artW = artworkView.widthAnchor.constraint(equalToConstant: 36)
        let artH = artworkView.heightAnchor.constraint(equalToConstant: 36)
        let lead = artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12)
        let trail = playPauseButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6)
        let minHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        minHeight.priority = UILayoutPriority(999)

        artworkWidthConstraint = artW
        artworkHeightConstraint = artH
        leadingConstraint = lead
        trailingConstraint = trail

        NSLayoutConstraint.activate([
            minHeight,
            artW,
            artH,
            lead,
            artworkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            artworkView.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            artworkView.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),

            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: playPauseButton.leadingAnchor, constant: -8),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            playPauseButton.widthAnchor.constraint(equalToConstant: 44),
            playPauseButton.heightAnchor.constraint(equalToConstant: 44),
            trail,
            playPauseButton.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])

        updateForAccessoryEnvironment()
    }

    private func updateForAccessoryEnvironment() {
        let isInline = (traitCollection.tabAccessoryEnvironment == .inline)
        let artSize: CGFloat = isInline ? 28 : 36
        artworkWidthConstraint?.constant = artSize
        artworkHeightConstraint?.constant = artSize
        artworkView.cornerRadius = isInline ? 6 : 8
        leadingConstraint?.constant = isInline ? 8 : 12
        trailingConstraint?.constant = isInline ? -2 : -6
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
