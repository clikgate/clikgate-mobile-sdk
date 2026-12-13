import { useCallback, useEffect, useState } from 'react';
import {
  ScrollView,
  StatusBar,
  StyleSheet,
  Text,
  TextInput,
  TouchableOpacity,
  View,
} from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';

import {
  ClikgateMessages,
  ClikgateOverlayHost,
  ClikgatePlace,
  ClikgateScreen,
  type ClikgateSetupStep,
} from '@clikgate/react-native-engage';

import { VariablesPanel } from './VariablesPanel';

export type Screen = 'home' | 'wallet';

// The way to a screen from outside the component tree, as a navigation ref is in an app with a
// navigation library: a custom action registered at startup uses it (index.js).
let navigate: ((screen: Screen) => void) | null = null;

export function openScreen(screen: Screen): void {
  navigate?.(screen);
}

const titles: Record<Screen, string> = {
  home: 'Clikgate Engage example',
  wallet: 'Wallet',
};

function Button({ label, onPress }: { label: string; onPress: () => void }) {
  return (
    <TouchableOpacity
      onPress={onPress}
      accessibilityRole="button"
      style={styles.button}
      testID={label}
    >
      <Text style={styles.buttonLabel}>{label}</Text>
    </TouchableOpacity>
  );
}

/** Whether in-app messages are on, read again every second (the example has no other state). */
function useStatus(): string {
  const read = () => {
    const status = ClikgateMessages.status();
    return status.on ? 'on' : `off (${status.reason})`;
  };
  const [status, setStatus] = useState(read);
  useEffect(() => {
    const timer = setInterval(() => setStatus(read()), 1000);
    return () => clearInterval(timer);
  }, []);
  return status;
}

interface HostSwitch {
  mounted: boolean;
  toggle: () => void;
}

function HomeScreen({
  open,
  host,
}: {
  open: (screen: Screen) => void;
  host: HostSwitch;
}) {
  const status = useStatus();
  const [code, setCode] = useState('');
  const [note, setNote] = useState<string | null>(null);
  const [steps, setSteps] = useState<ClikgateSetupStep[] | null>(null);
  const [language, setLanguage] = useState('en');

  return (
    <ScrollView contentContainerStyle={styles.content}>
      <ClikgateScreen name="home" />
      {/* Story circles: a tap opens the story through the overlay host. No story, no room taken. */}
      <ClikgatePlace name="home_stories" style={styles.place} />
      {/* A place your team can put a banner, a card or a carousel in. Empty, it takes no room. */}
      <ClikgatePlace name="home_top" style={styles.place} />

      <Text style={styles.line} testID="status">
        In-app messages: {status}
      </Text>
      <Button label="Open wallet" onPress={() => open('wallet')} />
      <Button
        label={ClikgateMessages.isEnabled() ? 'Switch off' : 'Switch on'}
        onPress={() =>
          ClikgateMessages.setEnabled(!ClikgateMessages.isEnabled())
        }
      />
      <Text style={styles.line} testID="host">
        Overlay host:{' '}
        {host.mounted ? 'mounted' : 'not mounted (no pop-up, no story)'}
      </Text>
      <Button
        label={host.mounted ? 'Take the overlay host out' : 'Put it back'}
        onPress={host.toggle}
      />
      <Button
        label={`Language: ${language}`}
        onPress={() => {
          const next = language === 'en' ? 'fr' : 'en';
          setLanguage(next);
          ClikgateMessages.setLanguage(next);
        }}
      />

      <Text style={styles.heading}>Preview on this phone</Text>
      <TextInput
        value={code}
        onChangeText={setCode}
        placeholder="Code from the dashboard"
        autoCapitalize="none"
        autoCorrect={false}
        style={styles.input}
        testID="code"
      />
      <Button
        label="Pair"
        onPress={() => {
          ClikgateMessages.pair(code).then((paired) =>
            setNote(paired ? 'Paired' : 'Not paired')
          );
        }}
      />
      {note ? <Text style={styles.line}>{note}</Text> : null}

      <Text style={styles.heading}>Setup</Text>
      <Button
        label="Check my setup"
        onPress={() => {
          ClikgateMessages.checkSetup().then(setSteps);
        }}
      />
      {steps?.map((step) => (
        <Text key={step.name} style={styles.line}>
          {step.passed ? '✓' : '✗'} {step.name}
        </Text>
      ))}
      <Button
        label="Clear cache"
        onPress={() => ClikgateMessages.clearCache()}
      />

      <ClikgatePlace name="home_bottom" style={styles.place} />
    </ScrollView>
  );
}

function WalletScreen() {
  return (
    <ScrollView contentContainerStyle={styles.content}>
      <ClikgateScreen name="wallet" />
      <ClikgatePlace
        name="wallet_stories"
        screen="wallet"
        style={styles.place}
      />
      <ClikgatePlace name="wallet_banner" style={styles.place} />
      <VariablesPanel />
    </ScrollView>
  );
}

export default function App() {
  const [screen, setScreen] = useState<Screen>('home');
  const open = useCallback((next: Screen) => setScreen(next), []);
  // Taken out, a pop-up or a story that is up closes; story circles stay, and a tap opens nothing
  const [hostMounted, setHostMounted] = useState(true);
  const host = {
    mounted: hostMounted,
    toggle: () => setHostMounted((was) => !was),
  };

  useEffect(() => {
    navigate = setScreen;
    return () => {
      navigate = null;
    };
  }, []);

  return (
    <SafeAreaProvider>
      <StatusBar barStyle="dark-content" />
      <SafeAreaView style={styles.root} edges={['top', 'bottom']}>
        <View style={styles.header}>
          {screen !== 'home' ? (
            <TouchableOpacity
              onPress={() => open('home')}
              accessibilityRole="button"
              testID="back"
            >
              <Text style={styles.back}>‹ Back</Text>
            </TouchableOpacity>
          ) : null}
          <Text style={styles.title}>{titles[screen]}</Text>
        </View>
        {screen === 'home' ? (
          <HomeScreen open={open} host={host} />
        ) : (
          <WalletScreen />
        )}
      </SafeAreaView>
      {/* Once, next to the app's screens: bottom sheets, dialogs, full-screen messages and stories show over them. */}
      {hostMounted ? <ClikgateOverlayHost /> : null}
    </SafeAreaProvider>
  );
}

const styles = StyleSheet.create({
  root: { flex: 1, backgroundColor: '#f6f6fb' },
  header: { flexDirection: 'row', alignItems: 'center', padding: 16, gap: 12 },
  back: { fontSize: 17, color: '#3f51b5' },
  title: { fontSize: 20, fontWeight: '600' },
  content: { padding: 16 },
  place: { marginBottom: 12 },
  heading: { fontSize: 16, fontWeight: '600', marginTop: 20, marginBottom: 8 },
  line: { fontSize: 15, marginBottom: 8 },
  input: {
    borderWidth: 1,
    borderColor: '#c5cae9',
    borderRadius: 8,
    paddingHorizontal: 12,
    paddingVertical: 8,
    marginBottom: 8,
    backgroundColor: '#ffffff',
  },
  button: {
    paddingVertical: 12,
    paddingHorizontal: 16,
    borderRadius: 8,
    backgroundColor: '#3f51b5',
    marginBottom: 8,
  },
  buttonLabel: { color: '#ffffff', fontSize: 15, fontWeight: '600' },
});
