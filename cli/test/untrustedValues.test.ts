import { describe, expect, it } from 'vitest';
import { browserAddress } from '../src/api/device';
import { ApiError } from '../src/api/client';
import { checkedApp } from '../src/api/clikgate';
import { checkedApiUrl, UsageError } from '../src/args';

describe('values from the API are checked before they reach the project files', () => {
  const app = { id: 'app_1', platform: 'android' as const, name: 'Shop' };

  it('passes an app with values of the expected shape', () => {
    const good = {
      ...app,
      sdk_key_test: 'cg_sdk_test_abc123',
      link_subdomain: 'shop',
      uri_scheme: 'shop',
      link_hostnames: { live: 'shop.ciz.to', test: 'shop.dev.ciz.to' },
      app_link_domains: { release: ['shop.ciz.to', 'go.shop.com'], debug: ['shop.dev.ciz.to'] },
    };
    expect(checkedApp(good)).toBe(good);
    expect(checkedApp({ ...app, link_subdomain: null, uri_scheme: null, link_hostnames: null })).toBeTruthy();
  });

  it.each([
    ['sdk_key_test', "x'); evil(); ('"],
    ['sdk_key_test', 'cg_sdk_live_abc'],
    ['uri_scheme', 'shop"><data android:scheme="x'],
    ['link_subdomain', 'shop.evil'],
    ['link_hostnames', { live: 'shop.ciz.to"/><x', test: 'shop.dev.ciz.to' }],
    ['app_link_domains', { release: ["a.com'); evil(); ('"], debug: [] }],
    ['app_link_domains', { release: ['a.com'], debug: ['b.com\nevil'] }],
  ])('refuses %s = %j', (field, value) => {
    expect(() => checkedApp({ ...app, [field]: value })).toThrow(ApiError);
  });
});

describe('the address opened in the browser', () => {
  it('opens the dashboard over https and pages on this computer', () => {
    expect(browserAddress('https://app.clikgate.com/cli?code=ABCD-1234')).toBe('https://app.clikgate.com/cli?code=ABCD-1234');
    expect(browserAddress('http://localhost:7010/cli?code=ABCD-1234')).toBe('http://localhost:7010/cli?code=ABCD-1234');
    expect(browserAddress('http://127.0.0.1:7099/cli')).toBe('http://127.0.0.1:7099/cli');
  });

  it.each([
    'file:///Applications/Calculator.app',
    'http://app.clikgate.com/cli',
    'https://evil.example/cli',
    'https://app.clikgate.com.evil.example/cli',
    'https://user:pw@app.clikgate.com/cli',
    'javascript:alert(1)',
    'not a url',
  ])('never opens %s', (address) => {
    expect(browserAddress(address)).toBeUndefined();
  });
});

describe('--api-url', () => {
  it('takes https, and http for this computer only', () => {
    expect(checkedApiUrl('https://api.clikgate.com/')).toBe('https://api.clikgate.com');
    expect(checkedApiUrl('http://localhost:8000')).toBe('http://localhost:8000');
    expect(checkedApiUrl('http://127.0.0.1:8000/')).toBe('http://127.0.0.1:8000');
  });

  it.each(['http://api.example.com', 'ftp://api.clikgate.com', 'https://user:pw@api.clikgate.com', 'api.clikgate.com'])('refuses %s', (value) => {
    expect(() => checkedApiUrl(value)).toThrow(UsageError);
  });
});
