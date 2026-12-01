import * as React from 'react';
import {
  Animated,
  Easing,
  Platform,
  type StyleProp,
  StyleSheet,
  type ViewStyle,
} from 'react-native';

import { screenNow, subscribeToScreen } from './ClikgateMessages';
import { Boundary } from './internal/Boundary';
import { gateState, subscribeToGate } from './internal/gate';
import { guard, guarded } from './internal/guard';
import { tellPlaceFailed } from './internal/native';
import type { NativeProps } from './specs/ClikgatePlaceViewNativeComponent';

declare const require: (name: string) => unknown;

export interface ClikgatePlaceProps {
  /**
   * The place's name, as it appears in the dashboard: lowercase letters, digits and `_`, starting
   * with a letter, for example `home_top`. Anything else shows nothing.
   */
  name: string;
  /**
   * The screen the place sits on, by the name your app gives `ClikgateMessages.setScreen`.
   *
   * Give it when the screen can be covered by another while it stays mounted (a stack that keeps
   * its screens, an overlay, a sheet): the place then shows its message, and a view is counted,
   * only while your app says it is on that screen. Report the screen again when the person comes
   * back to it. Left out, the place shows wherever it is mounted, and the dashboard lists it
   * under the screen your app was on when the place first appeared.
   */
  screen?: string;
  /**
   * Where the place sits among its neighbours: its width, its side margins and the margins above
   * and below it. The height is the message's own. Margins above and below apply only while a
   * message shows, so an empty place leaves nothing behind; padding and borders above and below
   * aren't used.
   */
  style?: StyleProp<ViewStyle>;
  testID?: string;
}

/** A place's name: lowercase letters, digits and `_`, starting with a letter, at most 60 characters. */
export const PLACE_KEY = /^[a-z][a-z0-9_]{0,59}$/;

/** No message is taller than this many layout units: a height beyond it isn't a height. */
const TALLEST = 10000;

/** The native places move to a new height in this time (Android 200 ms, iOS 250 ms). */
const MOVE_MS = Platform.OS === 'ios' ? 250 : 200;

type NativePlace = React.ComponentType<NativeProps>;
let nativePlace: NativePlace | null | undefined;

/** The native view of a place; null when it can't be had (the place then shows nothing). */
function loadNativePlace(): NativePlace | null {
  if (nativePlace === undefined) {
    nativePlace = guard('place.render', null, () => {
      const spec = require('./specs/ClikgatePlaceViewNativeComponent') as {
        default?: NativePlace;
      } | null;
      return spec?.default ?? null;
    });
  }
  return nativePlace;
}

/** Always: the height is the message's, whatever the app's style says about it. */
const OWN: ViewStyle = {
  flexDirection: 'column',
  alignItems: 'stretch',
  justifyContent: 'flex-start',
  flexGrow: 0,
  flexShrink: 0,
  flexBasis: 'auto',
  minHeight: 0,
  maxHeight: undefined,
  aspectRatio: undefined,
  paddingTop: 0,
  paddingBottom: 0,
  borderTopWidth: 0,
  borderBottomWidth: 0,
};

/** With no message: nothing of the place is left in the layout. */
const EMPTY: ViewStyle = { marginTop: 0, marginBottom: 0 };

/** While it has no message, and while it moves: the message never shows outside the place. */
const CLIPPED: ViewStyle = { overflow: 'hidden' };
/** At rest with a message: its shadow may reach past the place's edges, as in a native screen. */
const OPEN: ViewStyle = { overflow: 'visible' };

const NATIVE: ViewStyle = { alignSelf: 'stretch' };

interface PlaceProps {
  name: string;
  screen: string | undefined;
  /** The app's style for the place, already made one plain object (or nothing). */
  style: ViewStyle | undefined;
  testID: string | undefined;
}

/**
 * A place while in-app messages are on. It hosts the native add-on's own place view, which asks
 * for the message, prepares it and draws it; this component only gives it the room it asks for.
 * It exists only while the gate is open, so everything it holds goes when the gate closes.
 */
function OpenPlace({
  name,
  screen,
  style,
  testID,
}: PlaceProps): React.ReactElement | null {
  /** The height the native place asked for last: the room the native view gets. */
  const [room, setRoom] = React.useState(0);
  const [moving, setMoving] = React.useState(false);
  const [broken, setBroken] = React.useState(false);
  const height = React.useRef<Animated.Value | null>(null);
  if (height.current === null) height.current = new Animated.Value(0);
  const asked = React.useRef(0);
  const running = React.useRef<Animated.CompositeAnimation | null>(null);

  // Gone from the screen: nothing keeps moving, nothing is told afterwards
  React.useEffect(
    () => () => {
      guard('place.effect', undefined, () => {
        running.current?.stop();
        running.current = null;
      });
    },
    []
  );

  const onPlaceHeight = React.useCallback(
    (event: { nativeEvent?: { height?: unknown; animated?: unknown } }) => {
      const taken = guard('place.height', false, () => {
        const said = event?.nativeEvent;
        const wanted = said?.height;
        if (
          typeof wanted !== 'number' ||
          !Number.isFinite(wanted) ||
          wanted < 0 ||
          wanted > TALLEST
        ) {
          throw new RangeError('height');
        }
        if (wanted === asked.current) return true;
        const value = height.current;
        if (value === null) return true;
        asked.current = wanted;
        running.current?.stop();
        running.current = null;
        setRoom(wanted);
        if (said?.animated === true) {
          const move = Animated.timing(value, {
            toValue: wanted,
            duration: MOVE_MS,
            easing: Easing.inOut(Easing.ease),
            useNativeDriver: false,
            // Not an "interaction": work the app put off until its own animations end doesn't wait for this
            isInteraction: false,
          });
          running.current = move;
          setMoving(true);
          move.start(
            guarded('place.animation', (result: { finished: boolean }) => {
              // A move that was cut short is followed by the one that cut it
              if (!result.finished || running.current !== move) return;
              running.current = null;
              setMoving(false);
            })
          );
        } else {
          value.setValue(wanted);
          setMoving(false);
        }
        return true;
      });
      if (!taken) {
        // What the native view said can't be used: the place gives up, and the native place
        // takes down and reports what it shows
        tellPlaceFailed(name, 'render_failed');
        setBroken(true);
      }
    },
    [name]
  );

  if (broken) return null;
  const Native = loadNativePlace();
  if (Native === null) return null;
  const empty = room === 0 && !moving;
  return (
    <Animated.View
      style={[
        style,
        OWN,
        { height: height.current },
        empty ? EMPTY : null,
        empty || moving ? CLIPPED : OPEN,
      ]}
      testID={testID}
    >
      <Native
        style={[NATIVE, { height: room }]}
        placeKey={name}
        // Only a screen the app named for this place: the native add-on holds a place to its
        // screen, and the screen the app happened to be on when the place appeared is no such word
        screenName={screen}
        onPlaceHeight={onPlaceHeight}
      />
    </Animated.View>
  );
}

/**
 * A place: nothing at all until in-app messages are on, then the open place. A place that says
 * which screen it sits on is there only while the app says it is on that screen: under another
 * screen nobody sees it, so nothing is shown there and no view is counted.
 */
function Place(props: PlaceProps): React.ReactElement | null {
  const gate = React.useSyncExternalStore(subscribeToGate, gateState);
  const { screen } = props;
  // Only whether this place's screen is in front is taken from the app's screens: a place that
  // names none isn't drawn again when the app moves on
  const inFront = React.useSyncExternalStore(subscribeToScreen, () => {
    const current = screenNow();
    return screen === undefined || current === null || current === screen;
  });
  if (!gate.on || !inFront) return null;
  return <OpenPlace {...props} />;
}

/**
 * A named place in one of your screens where your team can show an in-app message from the
 * Clikgate dashboard: an inline banner, a card or a carousel.
 *
 * ```tsx
 * <ClikgatePlace name="home_top" style={{ marginBottom: 12 }} />
 * ```
 *
 * While there is no message for this person the place takes no height, and its margins above and
 * below take none either. When a message is ready (its content and every image already on the
 * phone) the place opens to the message's height in one short move, or at once when the phone has
 * animations off. The message is drawn by the native Clikgate Engage add-on with native views.
 *
 * Give the place the width the message should have and leave its height to it. In a parent that
 * spaces its children with `gap`, an empty place still counts as a child: give the place margins
 * instead. Keep places out of the rows of a recycled list (in a list's header they are fine).
 *
 * Whatever goes wrong in or under a place, the place shows nothing and your screen is as it was
 * without it.
 */
export function ClikgatePlace(
  props: ClikgatePlaceProps
): React.ReactElement | null {
  return guard('place.render', null, () => {
    // React itself calls a component without props to learn where it is in the code (for the
    // stack of an error or a warning): that is not a failure, and nothing is shown for it
    const given = props?.name;
    const name =
      typeof given === 'string' && PLACE_KEY.test(given) ? given : null;
    // A name that isn't one shows nothing, and nothing is created for it
    if (name === null) return null;
    // The style is the app's own: one that can't be read is left out, and isn't held against
    // in-app messages
    const style = guard<ViewStyle | undefined>('place.style', undefined, () => {
      const flat: unknown = StyleSheet.flatten(props.style);
      return typeof flat === 'object' && flat !== null
        ? ({ ...flat } as ViewStyle)
        : undefined;
    });
    const screen = typeof props.screen === 'string' ? props.screen.trim() : '';
    return (
      <Boundary site="place.render" placeKey={name}>
        <Place
          key={name}
          name={name}
          screen={
            screen.length > 0 && screen.length <= 100 ? screen : undefined
          }
          style={style}
          testID={props.testID}
        />
      </Boundary>
    );
  });
}

/** Tests only: looks for the native view again. */
export function resetPlaceForTests(): void {
  nativePlace = undefined;
}
