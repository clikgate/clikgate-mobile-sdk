/**
 * Types used by the codegen specs in this folder.
 *
 * @react-native/codegen matches these types by name (`UnsafeObject` is a generic object, `Double` a
 * number, `DirectEventHandler` an event sent to one component) in every version from React Native
 * 0.76 on. React Native itself only exports them, as `CodegenTypes`, from 0.80, so the specs import
 * them from here. They must stay in their own file: codegen resolves an alias declared inside a spec
 * file instead of matching it by name.
 */
import type { NativeSyntheticEvent } from 'react-native';

export type UnsafeObject = object;

export type Double = number;

export type DirectEventHandler<T> = (
  event: NativeSyntheticEvent<T>
) => void | Promise<void>;
