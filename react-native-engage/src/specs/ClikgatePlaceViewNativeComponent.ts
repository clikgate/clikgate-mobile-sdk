import type { HostComponent, ViewProps } from 'react-native';
import { codegenNativeComponent } from 'react-native';
import type { DirectEventHandler, Double } from './codegenTypes';

/** The height the place needs now, in layout units; zero while it has no message. */
type PlaceHeightEvent = Readonly<{
  height: Double;
  /** True when the native place is moving to that height in a short animation. */
  animated: boolean;
}>;

/**
 * Codegen spec of the native view behind `ClikgatePlace`: it hosts the native add-on's own place
 * view, which asks for, prepares and draws the message. JavaScript only gives it room.
 */
export interface NativeProps extends ViewProps {
  placeKey: string;
  /** The screen the place sits on, when the app named it for this place. */
  screenName?: string;
  onPlaceHeight?: DirectEventHandler<PlaceHeightEvent>;
}

export default codegenNativeComponent<NativeProps>(
  'ClikgatePlaceView'
) as HostComponent<NativeProps>;
