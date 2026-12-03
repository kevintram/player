import UIKit

final class ArtworkTileView: UIView {
    private let imageView = UIImageView()
    private let waveformImageView = UIImageView()
    private let videoBadgeContainer = UIView()
    private let videoBadgeIcon = UIImageView()

    private var currentArtworkFile: String?
    private var currentBucket: ArtworkLoader.SizeBucket = .thumbnail
    private var loadTask: Task<Void, Never>?
    private var lastWaveformLargeState = false

    var cornerRadius: CGFloat {
        didSet {
            layer.cornerRadius = cornerRadius
        }
    }

    init(cornerRadius: CGFloat = 12) {
        self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backgroundColor = ThemeColors.waveformTileBackground
        layer.cornerRadius = cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        let waveformConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        waveformImageView.image = UIImage(systemName: "waveform", withConfiguration: waveformConfig)
        waveformImageView.tintColor = ThemeColors.waveformIconTint
        waveformImageView.contentMode = .scaleAspectFit
        waveformImageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(waveformImageView)

        videoBadgeContainer.backgroundColor = UIColor.black.withAlphaComponent(0.38)
        videoBadgeContainer.layer.cornerRadius = 9
        videoBadgeContainer.layer.borderWidth = 0.75
        videoBadgeContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.55).cgColor
        videoBadgeContainer.isHidden = true
        videoBadgeContainer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(videoBadgeContainer)

        let playConfig = UIImage.SymbolConfiguration(pointSize: 7.5, weight: .bold)
        videoBadgeIcon.image = UIImage(systemName: "play.fill", withConfiguration: playConfig)
        videoBadgeIcon.tintColor = .white
        videoBadgeIcon.contentMode = .scaleAspectFit
        videoBadgeIcon.translatesAutoresizingMaskIntoConstraints = false
        videoBadgeContainer.addSubview(videoBadgeIcon)

        NSLayoutConstraint.activate([
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),

            waveformImageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            waveformImageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            waveformImageView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.55),
            waveformImageView.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, multiplier: 0.55),

            videoBadgeContainer.widthAnchor.constraint(equalToConstant: 18),
            videoBadgeContainer.heightAnchor.constraint(equalToConstant: 18),
            videoBadgeContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            videoBadgeContainer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),

            videoBadgeIcon.centerXAnchor.constraint(equalTo: videoBadgeContainer.centerXAnchor, constant: 0.5),
            videoBadgeIcon.centerYAnchor.constraint(equalTo: videoBadgeContainer.centerYAnchor)
        ])
    }

    override func layoutSubviews() {
        if bounds.width > 0 {
            let isLarge = bounds.width >= 140
            if lastWaveformLargeState != isLarge {
                lastWaveformLargeState = isLarge
                let pointSize: CGFloat = isLarge ? 64 : 22
                let weight: UIImage.SymbolWeight = isLarge ? .medium : .semibold
                let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                waveformImageView.image = UIImage(systemName: "waveform", withConfiguration: config)
            }
        }
        super.layoutSubviews()
    }

    func configure(
        artworkFile: String?,
        isVideo: Bool,
        showsVideoBadge: Bool = true,
        bucket: ArtworkLoader.SizeBucket = .thumbnail,
        loader: ArtworkLoader
    ) {
        videoBadgeContainer.isHidden = !(isVideo && showsVideoBadge)

        if currentArtworkFile == artworkFile && currentBucket == bucket {
            if artworkFile == nil || imageView.image != nil {
                return
            }
            if let file = artworkFile, loader.isKnownMissing(filename: file) {
                return
            }
        }

        loadTask?.cancel()
        currentArtworkFile = artworkFile
        currentBucket = bucket

        guard let artworkFile, !loader.isKnownMissing(filename: artworkFile) else {
            imageView.image = nil
            imageView.isHidden = true
            waveformImageView.isHidden = false
            return
        }

        if let cached = loader.cachedImage(for: artworkFile, bucket: bucket) {
            imageView.image = cached
            imageView.isHidden = false
            waveformImageView.isHidden = true
            return
        }

        imageView.image = nil
        imageView.isHidden = true
        waveformImageView.isHidden = false

        loadTask = Task { @MainActor [weak self] in
            let image = await loader.loadImage(for: artworkFile, bucket: bucket)
            guard !Task.isCancelled,
                  let self,
                  self.currentArtworkFile == artworkFile,
                  self.currentBucket == bucket else { return }
            if let image {
                self.imageView.image = image
                self.imageView.isHidden = false
                self.waveformImageView.isHidden = true
            }
        }
    }

    func resetForReuse() {
        loadTask?.cancel()
        loadTask = nil
        currentArtworkFile = nil
        currentBucket = .thumbnail
        imageView.image = nil
        imageView.isHidden = true
        waveformImageView.isHidden = false
        videoBadgeContainer.isHidden = true
        alpha = 1
    }
}
