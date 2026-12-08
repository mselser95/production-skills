// The `jest-expo` preset: Babel through babel-preset-expo, the React Native test environment, Expo's module mocks. Tests are under test/.
module.exports = {
  preset: 'jest-expo',
  roots: ['<rootDir>/test'],
  testMatch: ['**/*.test.ts', '**/*.test.tsx'],
  setupFilesAfterEnv: ['<rootDir>/jest.setup.ts'],
  // A run that finds no test is a failure (jest's own default is already to fail; stated so a config change shows in review).
  passWithNoTests: false,
};
