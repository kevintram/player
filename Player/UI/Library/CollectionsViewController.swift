import UIKit

final class CollectionsViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ThemeColors.background
        title = "Collections"
        navigationItem.largeTitleDisplayMode = .inline

        var config = UIContentUnavailableConfiguration.empty()
        config.image = UIImage(
            systemName: "square.grid.2x2",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 40, weight: .regular)
        )
        config.imageProperties.tintColor = .tertiaryLabel
        config.secondaryText = "Coming Soon"
        config.secondaryTextProperties.color = ThemeColors.secondaryInk
        contentUnavailableConfiguration = config
    }
}
