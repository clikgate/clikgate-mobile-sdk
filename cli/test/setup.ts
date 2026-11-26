/**
 * No real network in tests: Apple's App Store lookup answers "not found" unless a test lists a bundle ID in
 * `appStoreListings`. Google's Digital Asset Links API and Apple's CDN fail like an unreachable network (doctor
 * reports "not checked") unless a test sets `assetLinksVerdicts` / `appleCdnFiles`. Everything else (the mock server
 * on localhost) goes to the real fetch.
 */
export const appStoreListings = new Map<string, { trackId: number; trackName: string }>();
/** `<host> <package> <SHA-256>` → linked (true/false). */
export const assetLinksVerdicts = new Map<string, boolean>();
/** Host → the apple-app-site-association body Apple's CDN serves (null: 404). */
export const appleCdnFiles = new Map<string, unknown>();
const realFetch = globalThis.fetch;
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });
globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const url = typeof input === 'string' ? input : input instanceof URL ? input.href : input.url;
  if (url.startsWith('https://itunes.apple.com/lookup')) {
    const bundleId = new URL(url).searchParams.get('bundleId') ?? '';
    const hit = appStoreListings.get(bundleId);
    const results = hit ? [{ ...hit, bundleId, trackViewUrl: `https://apps.apple.com/us/app/x/id${hit.trackId}?uo=4` }] : [];
    return json({ resultCount: results.length, results });
  }
  if (url.startsWith('https://digitalassetlinks.googleapis.com/')) {
    const q = new URL(url).searchParams;
    const key = `${(q.get('source.web.site') ?? '').replace('https://', '')} ${q.get('target.android_app.package_name')} ${q.get('target.android_app.certificate.sha256_fingerprint')}`;
    if (!assetLinksVerdicts.has(key)) throw new TypeError('fetch failed');
    return json(assetLinksVerdicts.get(key) ? { linked: true, maxAge: '3600s' } : { maxAge: '3600s', debugString: 'not linked' });
  }
  if (url.startsWith('https://app-site-association.cdn-apple.com/')) {
    const host = decodeURIComponent(url.split('/a/v1/')[1] ?? '');
    if (!appleCdnFiles.has(host)) throw new TypeError('fetch failed');
    const body = appleCdnFiles.get(host);
    return body === null ? new Response('Not found', { status: 404 }) : json(body);
  }
  return realFetch(input, init);
}) as typeof fetch;
