import { useState } from 'react';
import { StyleSheet, Text, TouchableOpacity, View } from 'react-native';

import {
  answerLabels,
  answerModes,
  formatNaira,
  session,
  signIn,
  signOut,
  type AnswerMode,
} from './session';

/**
 * Signs the example's person in and out and sets how the example's function answers. A message
 * drawn next shows the values, or its fallbacks: messages already on screen don't change.
 */
export function VariablesPanel() {
  const [user, setUser] = useState(session.user);
  const [answer, setAnswer] = useState<AnswerMode>(session.answer);

  return (
    <View style={styles.panel} testID="variables">
      <Text style={styles.heading}>App variables</Text>
      <Text style={styles.line}>
        {user === null
          ? 'Nobody signed in: messages show their fallbacks'
          : `Signed in as ${user.firstName} (${user.tier}), balance ${formatNaira(user.balance)}`}
      </Text>
      <Choice
        label={user === null ? 'Sign in' : 'Sign out'}
        onPress={() => {
          if (user === null) signIn();
          else signOut();
          setUser(session.user);
        }}
      />
      <Text style={styles.line}>The function answers:</Text>
      {answerModes.map((mode) => (
        <Choice
          key={mode}
          label={`${mode === answer ? '● ' : '○ '}${answerLabels[mode]}`}
          onPress={() => {
            session.answer = mode;
            setAnswer(mode);
          }}
        />
      ))}
    </View>
  );
}

function Choice({ label, onPress }: { label: string; onPress: () => void }) {
  return (
    <TouchableOpacity
      onPress={onPress}
      accessibilityRole="button"
      style={styles.choice}
      testID={label}
    >
      <Text style={styles.choiceLabel}>{label}</Text>
    </TouchableOpacity>
  );
}

const styles = StyleSheet.create({
  panel: { marginTop: 20 },
  heading: { fontSize: 16, fontWeight: '600', marginBottom: 8 },
  line: { fontSize: 15, marginBottom: 8 },
  choice: {
    paddingVertical: 10,
    paddingHorizontal: 12,
    borderRadius: 8,
    borderWidth: 1,
    borderColor: '#c5cae9',
    backgroundColor: '#ffffff',
    marginBottom: 6,
  },
  choiceLabel: { fontSize: 15, color: '#1a237e' },
});
