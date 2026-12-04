import { defineConfig } from 'vitest/config';

export default defineConfig({
  // .yaml files are bundled as text, as tsup's `loader` does for the build
  plugins: [
    {
      name: 'yaml-as-text',
      transform(code: string, id: string) {
        return id.endsWith('.yaml') ? { code: `export default ${JSON.stringify(code)};`, map: null } : undefined;
      },
    },
  ],
  test: {
    include: ['test/**/*.test.ts'],
    setupFiles: ['test/setup.ts'],
    testTimeout: 20000,
    // Hide flutter/pod/bundle on PATH so plans don't depend on the machine.
    env: { CLIKGATE_SETUP_NO_TOOLS: '1', CLIKGATE_NO_BROWSER: '1' },
  },
});
