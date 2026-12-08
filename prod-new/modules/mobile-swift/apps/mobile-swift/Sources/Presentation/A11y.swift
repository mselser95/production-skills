public enum A11yTrait: String, Equatable, Sendable, CaseIterable {
  case button, header, staticText, notEnabled, updatesFrequently
}

/// What a screen reader is told, as DATA: the view layer renders it and decides nothing.
public struct A11y: Equatable, Sendable {
  public let label: String
  /// Empty when there is none.
  public let value: String
  public let hint: String
  public let traits: [A11yTrait]
  public let identifier: String

  public init(
    label: String, value: String = "", hint: String = "", traits: [A11yTrait], identifier: String
  ) {
    self.label = label
    self.value = value
    self.hint = hint
    self.traits = traits
    self.identifier = identifier
  }
}
