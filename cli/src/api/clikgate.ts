import { SDK_KEY_TEST, SHARED_PLATFORM_DOMAINS, TEST_LINK_DOMAIN } from '../constants';
import { ApiClient, ApiError } from './client';

/** The CLI token's allow-list (B.2). Responses are read leniently: unknown fields are ignored. */

export interface App {
  id: string;
  platform: 'ios' | 'android';
  name: string;
  bundle_id?: string | null;
  team_id?: string | null;
  package_name?: string | null;
  /** Release signing keys (Play App Signing, upload key): listed on live hosts. */
  sha256_cert_fingerprints?: string[];
  /** Signing keys of debug and shared test builds (Android): listed only on the test host. */
  test_sha256_cert_fingerprints?: string[];
  /** Extra package names / bundle IDs of test builds (e.g. `com.example.app.debug`). */
  test_identifiers?: string[];
  /** Where teammates get the test build; test links opened without the app go there. */
  test_build_url?: string | null;
  /** Publishable test key; the CLI token never receives the live `sdk_key`. */
  sdk_key_test?: string;
  sdk_settings?: { shared_domain_app_links?: boolean; test_domain_app_links?: boolean; [k: string]: unknown };
  /** The app's link subdomain (never null; an unconfirmed suggestion for older apps). */
  link_subdomain?: string | null;
  link_subdomain_confirmed?: boolean;
  link_subdomain_editable?: boolean;
  link_hostnames?: { live: string; test: string } | null;
  /** The hosts to write: release = the app subdomain + active custom domains, debug = the test subdomain. Empty while unconfirmed; never a shared domain. */
  app_link_domains?: { release: string[]; debug: string[] } | null;
  /** `<scheme>://` for the link page's "Open in app" button. */
  uri_scheme?: string | null;
  ios_app_store_id?: string | null;
  store_url?: string | null;
  /** Where the download link sends computer visitors (the company website). */
  website_url?: string | null;
}

/** `https://<link subdomain>/download`: the app if installed, else the store; computers go to the website. */
export interface DownloadLink {
  url: string;
  link_id?: string;
  slug?: string;
  destination_url?: string;
  computer_destination?: 'website' | 'store_page';
  ios_store_ready?: boolean;
  android_ready?: boolean;
  /** `active` unless someone paused or archived it in the dashboard (setup never undoes that). */
  status?: string;
}

export interface SubdomainAvailability {
  name: string;
  available: boolean;
  reason?: 'invalid_format' | 'reserved' | 'blocked' | 'taken' | null;
  message?: string | null;
  suggestion?: string | null;
  hostnames?: { live: string; test: string } | null;
}

export interface Domain {
  id: string;
  hostname: string;
  status?: string;
  mode?: string;
  platform_tier?: string | null;
  eligible_for_new_links?: boolean | null;
  /** `custom`, `platform` or `app_subdomain`. */
  kind?: string;
}

export interface FileCheck {
  applies?: boolean;
  served?: boolean;
  contains_app?: boolean;
  problem?: string | null;
}

export interface SetupCheck {
  object?: string;
  app?: {
    id?: string;
    platform?: string;
    bundle_id?: string | null;
    package_name?: string | null;
    team_id?: string | null;
    team_id_present?: boolean;
    sha256_cert_fingerprints?: string[];
    fingerprints_present?: boolean;
    test_sha256_cert_fingerprints?: string[];
    test_identifiers?: string[];
    test_build_url?: string | null;
    link_subdomain?: string | null;
    link_subdomain_confirmed?: boolean;
    link_hostnames?: { live: string; test: string } | null;
  };
  app_link_domains?: { release: string[]; debug: string[] } | null;
  shared_domains?: string[];
  domains?: { hostname: string; mode?: string; aasa?: FileCheck; assetlinks?: FileCheck }[];
  sdk?: {
    first_test_request_at?: string | null;
    last_test_request_at?: string | null;
    sdk_version?: string | null;
    platform?: string | null;
    warnings?: { code?: string; severity?: string; message?: string }[];
  };
  next_steps?: { message: string; doc_url?: string | null }[];
}

export function isTestDomain(d: Domain): boolean {
  return d.mode === 'test' || d.platform_tier === 'test' || d.hostname === TEST_LINK_DOMAIN;
}

export function isSharedPlatformDomain(host: string): boolean {
  return SHARED_PLATFORM_DOMAINS.includes(host);
}

/** Live domains new links can use: active, not the test domain, eligible for this plan. */
export function liveDomains(domains: Domain[]): string[] {
  return domains
    .filter((d) => !isTestDomain(d) && (d.status === undefined || d.status === 'active') && d.eligible_for_new_links !== false)
    .map((d) => d.hostname.toLowerCase());
}

/** A host name as it may be written into a manifest, an entitlements file or source code. */
export const HOSTNAME_PATTERN = /^(?=.{1,253}$)[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$/i;
const SUBDOMAIN_PATTERN = /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/i;
const SCHEME_PATTERN = /^[a-z][a-z0-9+.-]{0,30}$/i;

function refuse(what: string): never {
  throw new ApiError(502, 'invalid_response', `Clikgate's answer held ${what} that isn't valid, so nothing was written. Run the command again; if it keeps happening, contact support.`);
}

function checkHosts(hosts: unknown, what: string): void {
  if (hosts == null) return;
  for (const h of Array.isArray(hosts) ? hosts : Object.values(hosts as Record<string, unknown>)) {
    if (h != null && (typeof h !== 'string' || !HOSTNAME_PATTERN.test(h))) refuse(what);
  }
}

/**
 * The values of an app that end up in the project's files (the test SDK key, link hosts, the URI scheme) are
 * checked here, before anything can use them: the files only ever get text of the expected shape, whatever the
 * server answered.
 */
export function checkedApp<T extends Partial<App>>(app: T): T {
  if (app == null || typeof app !== 'object') return app;
  if (app.sdk_key_test != null && (typeof app.sdk_key_test !== 'string' || !SDK_KEY_TEST.test(app.sdk_key_test))) refuse('a test SDK key');
  if (app.link_subdomain != null && app.link_subdomain !== '' && (typeof app.link_subdomain !== 'string' || !SUBDOMAIN_PATTERN.test(app.link_subdomain))) refuse('a link subdomain');
  if (app.uri_scheme != null && app.uri_scheme !== '' && (typeof app.uri_scheme !== 'string' || !SCHEME_PATTERN.test(app.uri_scheme))) refuse('a URI scheme');
  checkHosts(app.link_hostnames, 'a link host');
  checkHosts(app.app_link_domains?.release, 'a link host');
  checkHosts(app.app_link_domains?.debug, 'a link host');
  return app;
}

export class Clikgate {
  constructor(readonly api: ApiClient) {}

  async listApps(): Promise<App[]> {
    return (await this.api.list<App>('/v1/apps')).map(checkedApp);
  }
  async getApp(id: string): Promise<App> {
    return checkedApp(await this.api.get<App>(`/v1/apps/${encodeURIComponent(id)}`));
  }
  async createApp(body: Record<string, unknown>): Promise<App> {
    return checkedApp(await this.api.post<App>('/v1/apps', body));
  }
  async updateApp(id: string, body: Record<string, unknown>): Promise<App> {
    return checkedApp(await this.api.patch<App>(`/v1/apps/${encodeURIComponent(id)}`, body));
  }
  async checkSubdomain(name: string, platform: 'ios' | 'android', appId?: string): Promise<SubdomainAvailability> {
    const q = new URLSearchParams({ name, platform, ...(appId ? { app_id: appId } : {}) });
    const answer = await this.api.get<SubdomainAvailability>(`/v1/link-subdomains/availability?${q.toString()}`);
    if (answer?.suggestion != null && (typeof answer.suggestion !== 'string' || !SUBDOMAIN_PATTERN.test(answer.suggestion))) refuse('a link subdomain');
    checkHosts(answer?.hostnames, 'a link host');
    return answer;
  }
  async listDomains(): Promise<Domain[]> {
    const domains = await this.api.list<Domain>('/v1/domains');
    checkHosts(domains.map((d) => d?.hostname), 'a domain');
    return domains;
  }
  /** Creates the app's download link, or brings it up to date (same link every time). */
  ensureDownloadLink(appId: string): Promise<DownloadLink> {
    return this.api.post<DownloadLink>(`/v1/apps/${encodeURIComponent(appId)}/download-link`, {});
  }
  async setupCheck(appId: string): Promise<SetupCheck> {
    const check = await this.api.get<SetupCheck>(`/v1/cli/setup-check?app_id=${encodeURIComponent(appId)}`);
    checkHosts(check?.app_link_domains?.release, 'a link host');
    checkHosts(check?.app_link_domains?.debug, 'a link host');
    checkHosts(check?.app?.link_hostnames, 'a link host');
    return check;
  }
}
