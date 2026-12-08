/// Every accessibility identifier the views may use. The views apply `A11y.identifier` and nothing else; the module check ties each
/// constant here to a Linux test (a constant no test names is red), and each identifier a view uses to one of these.
public enum AccessibilityID {
  public static let screen = "account.screen"
  public static let heading = "account.heading"
  public static let refreshButton = "account.refresh"
  public static let retryButton = "account.retry"
  public static let loading = "account.loading"
  public static let empty = "account.empty"
  public static let errorTitle = "account.error.title"
  public static let errorDetail = "account.error.detail"
  public static let nameRow = "account.name"
  public static let balanceRow = "account.balance"
  public static let startupError = "account.startup-error"

  public static let all: [String] = [
    screen, heading, refreshButton, retryButton, loading, empty, errorTitle, errorDetail, nameRow, balanceRow, startupError,
  ]
}
