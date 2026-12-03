import { AppRegistry } from 'react-native';
import { Clikgate } from '@clikgate/react-native';
import { ClikgateMessages } from '@clikgate/react-native-engage';

import App, { openScreen } from './src/App';
import { ExampleConfig } from './src/config';
import { name as appName } from './app.json';

// A custom action a message's button can run, registered before configure: a message whose
// button names an action the app hasn't registered isn't shown.
ClikgateMessages.registerAction('open_wallet', () => openScreen('wallet'));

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
