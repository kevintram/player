import UIKit

final class SpeedPopoverViewController: UIViewController {
    private static let presets: [(value: Double, label: String)] = [
        (0.8, "0.8"),
        (1.0, "1×"),
        (1.3, "1.3"),
        (1.5, "1.5"),
        (1.8, "1.8"),
        (2.0, "2")
    ]

    private let playbackController: PlaybackController
    private let decrementButton = UIButton(type: .system)
    private let readoutLabel = UILabel()
    private let incrementButton = UIButton(type: .system)
    private var presetButtons: [(value: Double, button: UIButton)] = []

    var onDismiss: (() -> Void)?

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 332, height: 126)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupViews()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDismiss?()
        }
    }

    override func updateProperties() {
        super.updateProperties()
        updateUI(for: playbackController.rate)
    }

    private func setupViews() {
        configureStepButton(decrementButton, symbol: "minus", accessibilityLabel: "Decrease speed") { [weak self] in
            guard let self else { return }
            self.playbackController.setSpeed(self.playbackController.rate - 0.1)
        }

        configureStepButton(incrementButton, symbol: "plus", accessibilityLabel: "Increase speed") { [weak self] in
            guard let self else { return }
            self.playbackController.setSpeed(self.playbackController.rate + 0.1)
        }

        readoutLabel.font = .monospacedDigitSystemFont(ofSize: 36, weight: .semibold)
        readoutLabel.textColor = ThemeColors.primaryInk
        readoutLabel.textAlignment = .center

        let topRow = UIStackView(arrangedSubviews: [decrementButton, readoutLabel, incrementButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.distribution = .equalSpacing

        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.alignment = .fill
        presetRow.distribution = .fillEqually
        presetRow.spacing = 6

        for preset in Self.presets {
            let button = UIButton(type: .system)
            button.layer.cornerRadius = 18
            button.layer.cornerCurve = .continuous
            button.clipsToBounds = true
            button.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            button.setTitle(preset.label, for: .normal)
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.playbackController.setSpeed(preset.value)
            }, for: .touchUpInside)
            presetButtons.append((preset.value, button))
            presetRow.addArrangedSubview(button)
        }

        let mainStack = UIStackView(arrangedSubviews: [topRow, presetRow])
        mainStack.axis = .vertical
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            mainStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            mainStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            mainStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        ])
    }

    private func configureStepButton(
        _ button: UIButton,
        symbol: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.tertiarySystemFill
        config.baseForegroundColor = ThemeColors.primaryInk
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        )
        button.configuration = config
        button.accessibilityLabel = accessibilityLabel
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func updateUI(for speed: Double) {
        let formatted = DurationFormatter.formatSpeed(speed)
        readoutLabel.attributedText = NSAttributedString(
            string: formatted,
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 36, weight: .semibold),
                .foregroundColor: ThemeColors.primaryInk,
                .kern: -1.2
            ]
        )
        decrementButton.isEnabled = speed > SettingsStore.minSpeed + 0.01
        incrementButton.isEnabled = speed < SettingsStore.maxSpeed - 0.01

        for (value, button) in presetButtons {
            let isSelected = abs(speed - value) < 0.01
            button.backgroundColor = isSelected ? ThemeColors.invertedBackground : UIColor.tertiarySystemFill
            button.setTitleColor(isSelected ? ThemeColors.invertedInk : ThemeColors.primaryInk, for: .normal)
            button.titleLabel?.font = .monospacedDigitSystemFont(
                ofSize: 14,
                weight: isSelected ? .bold : .semibold
            )
        }
    }
}
