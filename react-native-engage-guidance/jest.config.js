/** @type {import('jest').Config} */
module.exports = {
  preset: '@react-native/jest-preset',
  roots: ['<rootDir>/src'],
  testMatch: ["**/__tests__/**/*.test.ts?(x)"],
  modulePathIgnorePatterns: ['<rootDir>/lib'],
};
