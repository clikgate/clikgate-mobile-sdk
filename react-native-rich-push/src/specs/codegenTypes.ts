/**
 * Types used by the codegen spec in this folder. @react-native/codegen matches them by name (`UnsafeObject` is a
 * generic object) in every version from React Native 0.76 on. They must stay in their own file: codegen resolves an
 * alias declared inside a spec file instead of matching it by name.
 */
export type UnsafeObject = object;
