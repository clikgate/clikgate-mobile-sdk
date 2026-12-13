import { AppRegistry } from 'react-native';
import { Clikgate } from '@clikgate/react-native';
import { ClikgateMessages, Engage } from '@clikgate/react-native-engage';

import App, { openScreen } from './src/App';
import { ExampleConfig } from './src/config';
import { localVariables, messageValues } from './src/session';
import { name as appName } from './app.json';

// A custom action a message's button can run, registered before configure: a message whose
// button names an action the app hasn't registered isn't shown.
ClikgateMessages.registerAction('open_wallet', () => openScreen('wallet'));

// The app's own variables. Names are shared with Clikgate; values stay on this device and are
// never sent to Clikgate. The names are given before configure, so they go with the start; the
// function is given at every start of the JavaScript (after a reload too: this file runs again).
Engage.setLocalVariables(localVariables);
Engage.onMessageValues(messageValues);

// The Clikgate SDK first, then in-app messages with the organisation's public signing keys.
// ClikgateMessages.configure never rejects: the home screen shows whether messages are on.
Clikgate.configure({
  sdkKey: ExampleConfig.sdkKey,
  apiBaseUrl: ExampleConfig.apiBaseUrl || null,
  logLevel: 'debug',
})
  .catch((e) => console.warn('Clikgate.configure failed', e))
  .then(() =>
    ClikgateMessages.configure({
      signingKeys: ExampleConfig.signingKeys,
      languages: ['en', 'fr'],
      language: 'en',
    })
  );

AppRegistry.registerComponent(appName, () => App);
