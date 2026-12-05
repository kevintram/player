import AVKit
import UIKit

final class PlayerToolbarView: UIView {
    private let glassView = GlassFactory.makeGlassView(style: .regular, interactive: true)
    let speedButton = UIButton(type: .system)
    let airPlayContainer = UIView()
    private let airPlayPlaceholderView = UIImageView()
    private(set) var routePickerView: AVRoutePickerView?
    let upNextButton = UIButton(type: .system)

    var onSpeedTap: (() -> Void)?
    var onUpNextTap: (() -> Void)?

    var isSpeedActive: Bool = false {
        didSet { updateSpeedStyle() }
    }

    private var currentSpeedText: String = "1×"
    private var lastRenderedSpeed: Double?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        speedButton.cornerConfiguration = .capsule()
        speedButton.addAction(UIAction { [weak self] _ in
            self?.onSpeedTap?()
        }, for: .touchUpInside)
        speedButton.accessibilityLabel = "Playback Speed"

        let airPlayConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        airPlayPlaceholderView.image = UIImage(systemName: "airplayaudio", withConfiguration: airPlayConfig)
        airPlayPlaceholderView.tintColor = ThemeColors.primaryInk
        airPlayPlaceholderView.contentMode = .center
        airPlayPlaceholderView.translatesAutoresizingMaskIntoConstraints = false
        airPlayContainer.addSubview(airPlayPlaceholderView)
        NSLayoutConstraint.activate([
            airPlayPlaceholderView.centerXAnchor.constraint(equalTo: airPlayContainer.centerXAnchor),
            airPlayPlaceholderView.centerYAnchor.constraint(equalTo: airPlayContainer.centerYAnchor),
            airPlayPlaceholderView.widthAnchor.constraint(equalToConstant: 44),
            airPlayPlaceholderView.heightAnchor.constraint(equalToConstant: 44)
        ])

        let listConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        upNextButton.setImage(UIImage(systemName: "list.bullet", withConfiguration: listConfig), for: .normal)
        upNextButton.tintColor = ThemeColors.primaryInk
        upNextButton.accessibilityLabel = "Up Next"
        upNextButton.addAction(UIAction { [weak self] _ in
            self?.onUpNextTap?()
        }, for: .touchUpInside)

        let divider1 = makeDivider()
        let divider2 = makeDivider()

        let stack = UIStackView(arrangedSubviews: [speedButton, divider1, airPlayContainer, divider2, upNextButton])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.distribution = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 56),

            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),

            stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor, constant: -6),
            stack.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor, constant: -6),

            speedButton.heightAnchor.constraint(equalToConstant: 44),
            airPlayContainer.heightAnchor.constraint(equalToConstant: 44),
            upNextButton.heightAnchor.constraint(equalToConstant: 44),

            speedButton.widthAnchor.constraint(equalTo: airPlayContainer.widthAnchor),
            airPlayContainer.widthAnchor.constraint(equalTo: upNextButton.widthAnchor)
        ])

        updateSpeedStyle()
    }

    func installAirPlayPickerIfNeeded(prioritizesVideoDevices: Bool) {
        if let existing = routePickerView {
            existing.prioritizesVideoDevices = prioritizesVideoDevices
            return
        }
        let picker = AVRoutePickerView()
        picker.tintColor = ThemeColors.primaryInk
        picker.activeTintColor = .systemBlue
        picker.accessibilityLabel = "AirPlay"
        picker.prioritizesVideoDevices = prioritizesVideoDevices
        picker.translatesAutoresizingMaskIntoConstraints = false
        airPlayPlaceholderView.isHidden = true
        airPlayContainer.addSubview(picker)
        // Keep AVRoutePickerView square & centered so its internal AirPlay glyph never stretches.
        NSLayoutConstraint.activate([
            picker.centerXAnchor.constraint(equalTo: airPlayContainer.centerXAnchor),
            picker.centerYAnchor.constraint(equalTo: airPlayContainer.centerYAnchor),
            picker.widthAnchor.constraint(equalToConstant: 44),
            picker.heightAnchor.constraint(equalToConstant: 44)
        ])
        routePickerView = picker
    }

    func setSpeed(_ speed: Double) {
        guard lastRenderedSpeed != speed else { return }
        lastRenderedSpeed = speed
        let formatted = DurationFormatter.formatSpeed(speed)
        guard formatted != currentSpeedText else { return }
        currentSpeedText = formatted
        updateSpeedStyle()
    }

    private func updateSpeedStyle() {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: "gauge.with.needle",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        )
        config.title = currentSpeedText
        config.imagePadding = 6
        config.baseForegroundColor = isSpeedActive ? ThemeColors.invertedInk : ThemeColors.primaryInk
        config.background.backgroundColor = isSpeedActive ? ThemeColors.invertedBackground : .clear
        config.cornerStyle = .capsule
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .monospacedDigitSystemFont(ofSize: 15, weight: .bold)
            return out
        }
        speedButton.configuration = config
        speedButton.accessibilityValue = currentSpeedText
    }

    private func makeDivider() -> UIView {
        let view = UIView()
        view.backgroundColor = UIColor.separator
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 0.5),
            view.heightAnchor.constraint(equalToConstant: 22)
        ])
        return view
    }
}
