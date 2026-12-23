enum SettingsDestructiveConfirmation {
    #if DEBUG
    case rebuildDemo
    #endif
    case resetAllData

    private var keyPrefix: String {
        switch self {
        #if DEBUG
        case .rebuildDemo: "dialog.rebuildDemo"
        #endif
        case .resetAllData: "dialog.resetData"
        }
    }

    var titleKey: String {
        "\(keyPrefix).title"
    }

    var confirmKey: String {
        "\(keyPrefix).confirm"
    }

    var messageKey: String {
        "\(keyPrefix).message"
    }
}
