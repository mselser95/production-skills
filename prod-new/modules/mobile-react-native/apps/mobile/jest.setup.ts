// Nothing is configured here but the one native module every screen sits in: the safe-area provider's own jest mock (insets of zero). No network, no timers.
jest.mock('react-native-safe-area-context', () => jest.requireActual('react-native-safe-area-context/jest/mock').default);
