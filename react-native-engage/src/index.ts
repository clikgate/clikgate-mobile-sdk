/**
 * Clikgate Engage for React Native: in-app messages your team creates in Clikgate, drawn by the
 * native Clikgate Engage add-ons for Android and iOS. An add-on to `@clikgate/react-native`.
 */
// `Engage` is `ClikgateMessages` under the short name the guides use
export {
  ClikgateMessages,
  ClikgateMessages as Engage,
  type ClikgateMessagesConfig,
  type ClikgateMessagesStatus,
  type ClikgateSetupStep,
} from './ClikgateMessages';
export { ClikgatePlace, type ClikgatePlaceProps } from './ClikgatePlace';
export { ClikgateOverlayHost } from './ClikgateOverlayHost';
export {
  ClikgateScreen,
  type ClikgateScreenProps,
} from './features/ClikgateScreen';
export type {
  ClikgateMessageColors,
  ClikgateMessageTheme,
} from './features/theme';
export type { ClikgateActionHandler } from './internal/actions';
export type { OffReason as ClikgateMessagesOffReason } from './internal/gate';
export type {
  ClikgateLocalVariable,
  ClikgateMessageValues,
  ClikgateMessageValuesAnswer,
} from './internal/values';
export { VERSION } from './version';
