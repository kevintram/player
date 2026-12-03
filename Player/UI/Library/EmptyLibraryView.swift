import UIKit

final class EmptyLibraryView: UIView {
    var onChooseFiles: (() -> Void)?
    var onChooseFromPhotos: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        let iconConfig = UIImage.SymbolConfiguration(pointSize: 52, weight: .regular)
        let iconView = UIImageView(image: UIImage(systemName: "tray.and.arrow.down", withConfiguration: iconConfig))
        iconView.tintColor = ThemeColors.secondaryInk
        iconView.contentMode = .scaleAspectFit

        let titleLabel = UILabel()
        titleLabel.text = "Add Audio & Video"
        titleLabel.font = UIFontMetrics(forTextStyle: .title2).scaledFont(
            for: .systemFont(ofSize: 22, weight: .bold)
        )
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = ThemeColors.primaryInk
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0

        let subtitleLabel = UILabel()
        subtitleLabel.text = "From Files, Photos or another app."
        subtitleLabel.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: 16, weight: .regular)
        )
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = ThemeColors.secondaryInk
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0

        var filesConfig = UIButton.Configuration.filled()
        filesConfig.title = "Choose Files"
        filesConfig.cornerStyle = .capsule
        filesConfig.baseBackgroundColor = ThemeColors.invertedBackground
        filesConfig.baseForegroundColor = ThemeColors.invertedInk
        filesConfig.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 26, bottom: 13, trailing: 26)
        filesConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 17, weight: .semibold)
            return outgoing
        }
        let chooseFilesButton = UIButton(configuration: filesConfig, primaryAction: UIAction { [weak self] _ in
            self?.onChooseFiles?()
        })

        var photosConfig = UIButton.Configuration.plain()
        photosConfig.title = "Choose from Photos"
        photosConfig.baseForegroundColor = ThemeColors.primaryInk
        photosConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 17, weight: .semibold)
            return outgoing
        }
        let choosePhotosButton = UIButton(configuration: photosConfig, primaryAction: UIAction { [weak self] _ in
            self?.onChooseFromPhotos?()
        })

        let stack = UIStackView(arrangedSubviews: [
            iconView,
            titleLabel,
            subtitleLabel,
            chooseFilesButton,
            choosePhotosButton
        ])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(20, after: iconView)
        stack.setCustomSpacing(26, after: subtitleLabel)
        stack.setCustomSpacing(10, after: chooseFilesButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -36),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -32)
        ])
    }
}
