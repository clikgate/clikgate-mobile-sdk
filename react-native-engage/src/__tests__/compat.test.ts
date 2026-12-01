import {
  before,
  bridgeProblem,
  sdkProblem,
  versionNumbers,
} from '../internal/compat';
import {
  BRIDGE,
  BRIDGE_OLDEST,
  CLIKGATE_SDK_BELOW,
  CLIKGATE_SDK_MIN,
  VERSION,
} from '../version';

describe('reading versions', () => {
  it('reads up to four numbers, before any - or +', () => {
    expect(versionNumbers('2.1.8')).toEqual([2, 1, 8, 0]);
    expect(versionNumbers('3.2')).toEqual([3, 2, 0, 0]);
    expect(versionNumbers('3')).toEqual([3, 0, 0, 0]);
    expect(versionNumbers('3.2.0-beta.1')).toEqual([3, 2, 0, 0]);
    expect(versionNumbers('3.2.0+build.7')).toEqual([3, 2, 0, 0]);
    expect(versionNumbers('1.2.3.4')).toEqual([1, 2, 3, 4]);
    expect(versionNumbers('000123.0')).toEqual([123, 0, 0, 0]);
  });

  it('refuses anything that is not a version', () => {
    for (const bad of [
      '',
      '.',
      '1.',
      '.1',
      '1..2',
      '1.2.3.4.5',
      'v1.2.3',
      '1.2.x',
      '1,2',
      ' 1.2.3',
      '1.2.3 ',
      '-1',
      '+1',
      '1234567.0',
      '1.2.3\n',
      '٣.٢',
      'latest',
      '1'.repeat(41),
      null,
      undefined,
      218,
      {},
      ['2.1.8'],
    ]) {
      expect(versionNumbers(bad)).toBeNull();
    }
  });

  it('compares number by number', () => {
    expect(before('2.1.7', '2.1.8')).toBe(true);
    expect(before('2.1.8', '2.1.8')).toBe(false);
    expect(before('2.1.9', '2.1.8')).toBe(false);
    expect(before('2.1.10', '2.1.9')).toBe(false);
    expect(before('2.1.9', '2.1.10')).toBe(true);
    expect(before('2.9.0', '2.10.0')).toBe(true);
    expect(before('3.2', '3.2.0')).toBe(false);
    expect(before('3.2.0', '3.2')).toBe(false);
    expect(before('2.1.8-beta.1', '2.1.8')).toBe(false);
    expect(before('2.99.99', '3.0.0')).toBe(true);
    expect(before('3.0.0-rc.1', '3.0.0')).toBe(false);
  });

  it('never says a version it cannot read comes before another', () => {
    expect(before('nonsense', '2.1.8')).toBe(false);
    expect(before('2.1.8', 'nonsense')).toBe(false);
    expect(before(undefined, '2.1.8')).toBe(false);
  });
});

describe('the Clikgate SDK this release works with', () => {
  it('works with every version from the first one up to the next major', () => {
    expect(sdkProblem(CLIKGATE_SDK_MIN)).toBeNull();
    expect(sdkProblem('2.1.9')).toBeNull();
    expect(sdkProblem('2.2.0')).toBeNull();
    expect(sdkProblem('2.99.0')).toBeNull();
    expect(sdkProblem('2.1.8-beta.2')).toBeNull();
  });

  it('says in one line that an older SDK is too old, with both versions', () => {
    const problem = sdkProblem('2.1.7');
    expect(problem?.reason).toBe('sdk_too_old');
    expect(problem?.line).toBe(
      `Clikgate Engage ${VERSION} needs the Clikgate SDK (@clikgate/react-native) ${CLIKGATE_SDK_MIN} or later; ` +
        'this app has 2.1.7. In-app messages are off.'
    );
  });

  it('says in one line that a newer major needs a newer Engage', () => {
    for (const version of [CLIKGATE_SDK_BELOW, '3.0.1', '4.2.0']) {
      const problem = sdkProblem(version);
      expect(problem?.reason).toBe('sdk_too_new');
      expect(problem?.line).toContain(`versions before ${CLIKGATE_SDK_BELOW}`);
      expect(problem?.line).toContain(`this app has ${version}`);
      expect(problem?.line).toContain('Update Clikgate Engage.');
      expect(problem?.line).toContain('In-app messages are off.');
    }
  });

  it('says the SDK is missing when it is', () => {
    const problem = sdkProblem(undefined);
    expect(problem?.reason).toBe('sdk_missing');
    expect(problem?.line).toContain("it isn't in this app");
  });

  it('treats an SDK that cannot say its version as too old, without quoting it', () => {
    for (const odd of [null, '', 'nonsense', 42, {}, '2.1.8 <script>']) {
      const problem = sdkProblem(odd);
      expect(problem?.reason).toBe('sdk_too_old');
      expect(problem?.line).toBe(
        `Clikgate Engage ${VERSION} needs the Clikgate SDK (@clikgate/react-native) ${CLIKGATE_SDK_MIN} or later. ` +
          'In-app messages are off.'
      );
    }
  });

  it('writes only version characters into a line', () => {
    // Readable as a version, so it is quoted; nothing but its own characters can be
    const line = sdkProblem('1.0.0-' + 'a'.repeat(30))?.line ?? '';
    expect(line).toContain('this app has 1.0.0-aaaaaaaaaaaaaa.');
  });
});

describe('the native code this JavaScript can talk to', () => {
  it('accepts the bridge numbers it speaks', () => {
    for (let bridge = BRIDGE_OLDEST; bridge <= BRIDGE; bridge++) {
      expect(bridgeProblem({ bridge, version: '1.0.0' })).toBeNull();
    }
  });

  it('refuses any other, in one line', () => {
    for (const info of [
      { bridge: BRIDGE + 1, version: '1.1.0' },
      { bridge: BRIDGE_OLDEST - 1, version: '0.9.0' },
      { bridge: '1' },
      { bridge: 1.5 },
      { bridge: NaN },
      {},
      null,
      undefined,
      'nonsense',
      [],
    ]) {
      const line = bridgeProblem(info);
      expect(line).toContain("don't go together");
      expect(line).toContain('Rebuild the app');
      expect(line).toContain('In-app messages are off.');
    }
    expect(bridgeProblem({ bridge: BRIDGE + 1, version: '1.1.0' })).toContain(
      'the native code in this app (1.1.0)'
    );
    expect(bridgeProblem({ bridge: 99, version: 'x<y>' })).toContain(
      'the native code in this app and its JavaScript'
    );
  });
});
