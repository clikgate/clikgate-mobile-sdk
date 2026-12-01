// Text files bundled as strings (tsup `loader`, and the same in vitest.config.mts).
declare module '*.yaml' {
  const text: string;
  export default text;
}
