import type { HostComponent, ViewProps } from 'react-native';
import { codegenNativeComponent } from 'react-native';

/**
 * Codegen spec of the native view behind `ClikgateOverlayHost`. It has no size and draws nothing:
 * being in the app's window is how the native add-on learns which screen may hold a bottom sheet,
 * a dialog or a full-screen message.
 */

export interface NativeProps extends ViewProps {}

export default codegenNativeComponent<NativeProps>(
  'ClikgateOverlayHostView'
) as HostComponent<NativeProps>;
