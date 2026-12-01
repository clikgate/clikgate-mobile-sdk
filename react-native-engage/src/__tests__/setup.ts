// Runs before every test file. Tests run as a New Architecture app unless they say otherwise.
(globalThis as { nativeFabricUIManager?: unknown }).nativeFabricUIManager = {};

// The test renderer says once that it is deprecated; it is still the renderer React Native's own
// tests use.
const error = console.error;
console.error = (...args: unknown[]) => {
  if (
    typeof args[0] === 'string' &&
    args[0].includes('react-test-renderer is deprecated')
  ) {
    return;
  }
  error(...args);
};

// React checks that state changes in tests happen inside act().
(
  globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }
).IS_REACT_ACT_ENVIRONMENT = true;
