import UIKit

final class PlayerToolbarView: UIView {
    private let glassView = GlassFactory.makeGlassView(style: .regular, cornerRadius: 28, interactive: true)
    let speedButton = UIButton(type: .system)
    let airPlayContainer = UIView()
    private let airPlayFallbackButton = UIButton(type: .system)
    let upNextButton = UIButton(type: .system)

    var onSpeedTap: (() -> Void)?
    var onUpNextTap: (() -> Void)?
    var onAirPlayFallbackTap: (() -> Void)?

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

        speedButton.layer.cornerRadius = 22
        speedButton.layer.cornerCurve = .continuous
        speedButton.clipsToBounds = true
        speedButton.addAction(UIAction { [weak self] _ in
            self?.onSpeedTap?()
        }, for: .touchUpInside)
        speedButton.accessibilityLabel = "Playback Speed"

        let airPlayConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
        airPlayFallbackButton.setImage(UIImage(systemName: "airplayaudio", withConfiguration: airPlayConfig), for: .normal)
        airPlayFallbackButton.tintColor = ThemeColors.primaryInk
        airPlayFallbackButton.accessibilityLabel = "AirPlay"
        airPlayFallbackButton.addAction(UIAction { [weak self] _ in
            self?.onAirPlayFallbackTap?()
        }, for: .touchUpInside)
        airPlayFallbackButton.translatesAutoresizingMaskIntoConstraints = false
        airPlayContainer.addSubview(airPlayFallbackButton)
        NSLayoutConstraint.activate([
            airPlayFallbackButton.topAnchor.constraint(equalTo: airPlayContainer.topAnchor),
            airPlayFallbackButton.leadingAnchor.constraint(equalTo: airPlayContainer.leadingAnchor),
            airPlayFallbackButton.trailingAnchor.constraint(equalTo: airPlayContainer.trailingAnchor),
            airPlayFallbackButton.bottomAnchor.constraint(equalTo: airPlayContainer.bottomAnchor)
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

    func setSpeed(_ speed: Double) {
        guard lastRenderedSpeed != speed else { return }
        lastRenderedSpeed = speed
        let formatted = DurationFormatter.formatSpeed(speed)
        guard formatted != currentSpeedText else { return }
        currentSpeedText = formatted
        updateSpeedStyle()
    }

    func installAirPlayPicker(_ pickerView: UIView) {
        airPlayFallbackButton.isHidden = true
        for subview in airPlayContainer.subviews where subview !== airPlayFallbackButton {
            subview.removeFromSuperview()
        }
        pickerView.translatesAutoresizingMaskIntoConstraints = false
        airPlayContainer.addSubview(pickerView)
        // Keep AVRoutePickerView square & centered so its internal AirPlay glyph never stretches.
        NSLayoutConstraint.activate([
            pickerView.centerXAnchor.constraint(equalTo: airPlayContainer.centerXAnchor),
            pickerView.centerYAnchor.constraint(equalTo: airPlayContainer.centerYAnchor),
            pickerView.widthAnchor.constraint(equalToConstant: 44),
            pickerView.heightAnchor.constraint(equalToConstant: 44)
        ])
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
        config.background.cornerRadius = 22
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
