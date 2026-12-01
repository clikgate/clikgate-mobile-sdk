/**
 * The theme an app gives, turned into plain values for the native add-ons: every value checked,
 * whatever the app passed, and nothing that isn't usable is sent.
 */
import { themeArgs } from '../features/theme';

describe('a theme that is all there', () => {
  it('is passed on with every value written out the one way', () => {
    expect(
      themeArgs({
        colors: {
          primary: '#0b5fff',
          secondary: '#abc',
          surface: '#FFFFFF',
          text: '#111111ff',
          accent: '#FfAa00',
          onPrimary: '#fff',
          muted: '#6B7280',
        },
        darkColors: { primary: '#5c9dff', surface: '#121212' },
        cornerRadius: 12,
        appearance: 'system',
        fontFamily: '  Inter  ',
        fontWeights: [700, 400, 600],
      })
    ).toEqual({
      colors: {
        primary: '#0B5FFF',
        secondary: '#AABBCC',
        surface: '#FFFFFF',
        text: '#111111FF',
        accent: '#FFAA00',
        onPrimary: '#FFFFFF',
        muted: '#6B7280',
      },
      darkColors: { primary: '#5C9DFF', surface: '#121212' },
      cornerRadius: 12,
      appearance: 'system',
      fontFamily: 'Inter',
      fontWeights: [400, 600, 700],
    });
  });

  it('is a new plain object each time, and the theme given is not changed', () => {
    const theme = {
      colors: { primary: '#abc' },
      fontWeights: [700, 400],
    };
    const copy = JSON.parse(JSON.stringify(theme));
    const first = themeArgs(theme);
    const second = themeArgs(theme);
    expect(first).toEqual(second);
    expect(first).not.toBe(second);
    expect(theme).toEqual(copy);
    expect(JSON.parse(JSON.stringify(first))).toEqual(first);
  });
});

describe('nothing usable is null', () => {
  it.each([
    ['undefined', undefined],
    ['null', null],
    ['a number', 12],
    ['NaN', NaN],
    ['a string', '#FFFFFF'],
    ['true', true],
    ['a function', () => ({ colors: { primary: '#fff' } })],
    ['a symbol', Symbol('theme')],
    ['an array', [{ colors: { primary: '#fff' } }]],
    ['an empty object', {}],
    ['only unknown keys', { colours: { primary: '#fff' }, radius: 4 }],
    [
      'only values that are not usable',
      {
        colors: { primary: 'blue' },
        darkColors: null,
        cornerRadius: '12',
        appearance: 'auto',
        fontFamily: '   ',
        fontWeights: [450],
      },
    ],
  ])('%s', (_label, given) => {
    expect(themeArgs(given)).toBeNull();
  });
});

describe('colours', () => {
  const one = (value: unknown) =>
    (
      themeArgs({ colors: { primary: value } }) as {
        colors?: { primary?: string };
      } | null
    )?.colors?.primary ?? null;

  it.each([
    ['#abc', '#AABBCC'],
    ['#ABC', '#AABBCC'],
    ['#a1B2c3', '#A1B2C3'],
    ['#a1b2c380', '#A1B2C380'],
    ['#000', '#000000'],
    ['#00000000', '#00000000'],
  ])('%s is %s', (given, written) => {
    expect(one(given)).toBe(written);
  });

  it.each([
    ['a name', 'red'],
    ['no #', 'FFFFFF'],
    ['four digits', '#abcd'],
    ['five digits', '#abcde'],
    ['seven digits', '#abcdef0'],
    ['nine digits', '#abcdef000'],
    ['a letter that is not hex', '#ggg'],
    ['spaces around it', ' #fff '],
    ['a line break after it', '#fff\n'],
    ['rgb()', 'rgb(0, 0, 0)'],
    ['the empty string', ''],
    ['a lone #', '#'],
    ['a number', 0xffffff],
    ['null', null],
    ['an array', ['#fff']],
    ['an object', { hex: '#fff' }],
    ['true', true],
  ])('%s is left out', (_label, given) => {
    expect(one(given)).toBeNull();
  });

  it('keeps the usable tokens and leaves out the rest, unknown tokens included', () => {
    expect(
      themeArgs({
        colors: {
          primary: '#fff',
          secondary: 'blue',
          background: '#000',
          surface: 12,
          on_primary: '#000',
        },
      })
    ).toEqual({ colors: { primary: '#FFFFFF' } });
  });

  it('a colour set that is not an object, or has nothing usable, is absent', () => {
    for (const given of [null, 'x', 3, ['#fff'], {}, { primary: 'x' }]) {
      expect(themeArgs({ colors: given, cornerRadius: 1 })).toEqual({
        cornerRadius: 1,
      });
      expect(themeArgs({ darkColors: given, cornerRadius: 1 })).toEqual({
        cornerRadius: 1,
      });
    }
  });

  it('dark colours alone are a theme', () => {
    expect(themeArgs({ darkColors: { text: '#EEE' } })).toEqual({
      darkColors: { text: '#EEEEEE' },
    });
  });

  it('reads the tokens by name, an inherited one too, and nothing else', () => {
    const inherited = Object.create({ primary: '#fff' }) as object;
    expect(themeArgs({ colors: inherited })).toEqual({
      colors: { primary: '#FFFFFF' },
    });
    // A token name that is also a property of every object isn't one
    expect(themeArgs({ colors: { toString: '#fff' } })).toBeNull();
  });
});

describe('corner radius', () => {
  const radius = (value: unknown) =>
    (themeArgs({ cornerRadius: value }) as { cornerRadius?: number } | null)
      ?.cornerRadius ?? null;

  it.each([
    [0, 0],
    [8, 8],
    [12.5, 12.5],
    [64, 64],
    [65, 64],
    [1e9, 64],
    [Number.MAX_VALUE, 64],
    [-1, 0],
    [-1e9, 0],
  ])('%p is %p', (given, written) => {
    expect(radius(given)).toBe(written);
  });

  it('-0 is 0', () => {
    expect(Object.is(radius(-0), 0)).toBe(true);
  });

  it.each([
    ['NaN', NaN],
    ['Infinity', Infinity],
    ['-Infinity', -Infinity],
    ['a string', '12'],
    ['null', null],
    ['a boxed number', Object(12)],
    ['a bigint', BigInt(12)],
    ['an array', [12]],
  ])('%s is left out', (_label, given) => {
    expect(radius(given)).toBeNull();
  });
});

describe('appearance', () => {
  it.each(['light', 'dark', 'system'])('%s is kept', (given) => {
    expect(themeArgs({ appearance: given })).toEqual({ appearance: given });
  });

  it.each([
    ['Light'],
    ['DARK'],
    [' system'],
    ['auto'],
    [''],
    [null],
    [1],
    [true],
  ])('%p is left out', (given) => {
    expect(themeArgs({ appearance: given })).toBeNull();
  });
});

describe('font family', () => {
  const family = (value: unknown) =>
    (themeArgs({ fontFamily: value }) as { fontFamily?: string } | null)
      ?.fontFamily ?? null;

  it('is trimmed', () => {
    expect(family('Inter')).toBe('Inter');
    expect(family('\t Open Sans \n')).toBe('Open Sans');
    expect(family('inter_bold')).toBe('inter_bold');
  });

  it('is kept from 1 to 100 characters', () => {
    expect(family('a')).toBe('a');
    expect(family('a'.repeat(100))).toBe('a'.repeat(100));
    expect(family(` ${'a'.repeat(100)} `)).toBe('a'.repeat(100));
  });

  it.each([
    ['the empty string', ''],
    ['only spaces', '    '],
    ['101 characters', 'a'.repeat(101)],
    ['a number', 400],
    ['null', null],
    ['an array', ['Inter']],
    ['an object', { name: 'Inter' }],
  ])('%s is left out', (_label, given) => {
    expect(family(given)).toBeNull();
  });
});

describe('font weights', () => {
  const weights = (value: unknown) =>
    (themeArgs({ fontWeights: value }) as { fontWeights?: number[] } | null)
      ?.fontWeights ?? null;

  it('are the multiples of 100 from 100 to 900, each once, sorted', () => {
    expect(weights([900, 100, 500, 100, 900])).toEqual([100, 500, 900]);
    expect(weights([100, 200, 300, 400, 500, 600, 700, 800, 900])).toEqual([
      100, 200, 300, 400, 500, 600, 700, 800, 900,
    ]);
  });

  it('leave out every other entry', () => {
    expect(
      weights([
        0,
        50,
        150,
        400.5,
        1000,
        -100,
        '400',
        null,
        undefined,
        NaN,
        Infinity,
        [700],
        { weight: 700 },
        700,
      ])
    ).toEqual([700]);
  });

  it('read up to the first 100 entries', () => {
    const many = new Array(100).fill(400) as number[];
    expect(weights([...many, 700])).toEqual([400]);
    expect(weights([...many.slice(1), 700])).toEqual([400, 700]);
  });

  it('read a sparse list without walking all of it', () => {
    const sparse: number[] = [];
    sparse[2 ** 31] = 400;
    sparse[0] = 700;
    expect(weights(sparse)).toEqual([700]);
  });

  it.each([
    ['an empty list', []],
    ['no usable entry', [450, '700']],
    ['a number', 400],
    ['a string', '400,700'],
    ['null', null],
    ['an object', { 0: 400, length: 1 }],
  ])('%s is left out', (_label, given) => {
    expect(weights(given)).toBeNull();
  });

  it('a read-only list is fine', () => {
    expect(weights(Object.freeze([700, 400]))).toEqual([400, 700]);
  });
});

describe('what the app passes can not break it', () => {
  it('returns null for a theme whose values throw when read', () => {
    const theme = {
      get colors(): never {
        throw new Error('read');
      },
    };
    expect(() => themeArgs(theme)).not.toThrow();
    expect(themeArgs(theme)).toBeNull();
  });

  it('returns null for a proxy that throws on every read', () => {
    const trap = new Proxy(
      {},
      {
        get() {
          throw new TypeError('trap');
        },
      }
    );
    expect(themeArgs(trap)).toBeNull();
    expect(themeArgs({ colors: trap })).toBeNull();
  });

  it('takes an object without a prototype', () => {
    const theme = Object.assign(Object.create(null) as object, {
      appearance: 'dark',
    });
    expect(themeArgs(theme)).toEqual({ appearance: 'dark' });
  });

  it('a key whose value is left out is absent, not undefined', () => {
    const out = themeArgs({ cornerRadius: 4, appearance: 'auto' });
    expect(out).toEqual({ cornerRadius: 4 });
    expect(Object.keys(out ?? {})).toEqual(['cornerRadius']);
  });
});
