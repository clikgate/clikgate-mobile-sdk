/** @type {import('jest').Config} */
module.exports = {
  projects: [
    {
      displayName: 'library',
      preset: '@react-native/jest-preset',
      roots: ['<rootDir>/src'],
      testMatch: ['**/__tests__/**/*.test.ts', '**/__tests__/**/*.test.tsx'],
      setupFiles: ['<rootDir>/src/__tests__/setup.ts'],
      modulePathIgnorePatterns: ['<rootDir>/lib'],
    },
    {
      displayName: 'expo-plugin',
      testEnvironment: 'node',
      roots: ['<rootDir>/plugin'],
      testMatch: ['**/__tests__/**/*.test.ts'],
      transform: { '^.+\\.ts$': 'babel-jest' },
      modulePathIgnorePatterns: ['<rootDir>/plugin/build'],
    },
  ],
};
