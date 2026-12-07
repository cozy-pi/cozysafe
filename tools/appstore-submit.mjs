/**
 * Sends a build that is already on TestFlight to App Review, through the App Store Connect
 * API, as play-production.yml does for Google Play (docs/release-public.md, App Store):
 *
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/appstore-submit.mjs <build> [--submit] [--manual] [--mac] [--if-built]
 *
 * --mac: the Mac App Store version (the same app and page, platform macOS; since
 * 2026-12-08) instead of the iPhone one. --if-built: no build of that number on that
 * platform is not an error, only said (production.yml sends both platforms at once).
 * It makes (or reuses) the App Store version that matches the build's version, picks the
 * build, sets the release (automatic once approved, owner 2026-12-06; --manual waits for a
 * press in App Store Connect), and writes "What's
 * New" from store/text/<lang>.json (whats_new) in every language the version has. Without
 * --submit it stops there and says what it would send; with --submit it sends the version
 * for review. The rest of the page (texts, screenshots, privacy, review contact) carries
 * over from the version before: store-text-asc.mjs changes texts. When that version is
 * already waiting for review, --submit only sets its release (automatic or manual).
 * Nothing but Node: no packages.
 */
import { readFileSync, readdirSync } from 'node:fs';
import { createPrivateKey, sign } from 'node:crypto';

const BUNDLE_ID = 'com.cozypi.cozysafe';
// store/text file name → App Store locale (as in store-text-asc.mjs).
const LOCALE = {
  en: 'en-US', vi: 'vi', de: 'de-DE', es: 'es-ES', fr: 'fr-FR', id: 'id', it: 'it', ja: 'ja', ko: 'ko',
  pt: 'pt-BR', ru: 'ru', th: 'th', tr: 'tr', zh: 'zh-Hans', 'zh-Hant': 'zh-Hant',
};
const EDITABLE = ['PREPARE_FOR_SUBMISSION', 'DEVELOPER_REJECTED', 'REJECTED', 'METADATA_REJECTED', 'INVALID_BINARY'];
const IN_FLIGHT = ['WAITING_FOR_REVIEW', 'IN_REVIEW', 'PENDING_DEVELOPER_RELEASE', 'PROCESSING_FOR_DISTRIBUTION'];

const build = process.argv[2];
const submit = process.argv.includes('--submit');
const releaseType = process.argv.includes('--manual') ? 'MANUAL' : 'AFTER_APPROVAL';
const PLATFORM = process.argv.includes('--mac') ? 'MAC_OS' : 'IOS';
const ifBuilt = process.argv.includes('--if-built');
const releaseWord = releaseType === 'MANUAL' ? 'manual release' : 'released once approved';
const { KEY_ID, ISSUER, KEY_B64 } = process.env;
if (!KEY_ID || !ISSUER || !KEY_B64 || !/^\d+$/.test(build ?? '')) {
  console.error('Usage: KEY_ID=… ISSUER=… KEY_B64=… node tools/appstore-submit.mjs <build> [--submit]');
  process.exit(2);
}

const key = createPrivateKey(Buffer.from(KEY_B64, 'base64').toString('utf8'));
function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'ES256', kid: KEY_ID, typ: 'JWT' });
  const body = b64({ iss: ISSUER, iat: now, exp: now + 900, aud: 'appstoreconnect-v1' });
  const sig = sign('sha256', Buffer.from(`${head}.${body}`), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  return `${head}.${body}.${sig}`;
}
async function api(method, path, body, attempt = 0) {
  const r = await fetch(`https://api.appstoreconnect.apple.com/v1${path}`, {
    method,
    headers: { Authorization: `Bearer ${token()}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  // Apple answers 500/503 now and then; a few tries before giving up.
  if (r.status >= 500 && attempt < 4) {
    await new Promise((ok) => setTimeout(ok, 5000 * (attempt + 1)));
    return api(method, path, body, attempt + 1);
  }
  if (!r.ok) throw new Error(`${method} ${path} → ${r.status}: ${text}`);
  return text ? JSON.parse(text) : {};
}
const state = (x) => x.attributes.appStoreState ?? x.attributes.appVersionState ?? x.attributes.state;

const whatsNew = {};
for (const f of readdirSync('store/text').filter((f) => f.endsWith('.json'))) {
  const lang = f.slice(0, -5);
  if (!LOCALE[lang]) throw new Error(`store/text/${f}: no App Store locale for "${lang}"`);
  whatsNew[LOCALE[lang]] = JSON.parse(readFileSync(`store/text/${f}`, 'utf8')).whats_new;
}

const app = (await api('GET', `/apps?filter[bundleId]=${BUNDLE_ID}`)).data.find((a) => a.attributes.bundleId === BUNDLE_ID);
if (!app) throw new Error(`No app ${BUNDLE_ID}`);

// The build, processed, and the version it carries (1.0.17 for build 1204).
const found = await api('GET', `/builds?filter[app]=${app.id}&filter[version]=${build}&filter[preReleaseVersion.platform]=${PLATFORM}&include=preReleaseVersion&limit=5`);
const b = found.data?.[0];
if (!b && ifBuilt) {
  console.log(`No ${PLATFORM} build ${build} on App Store Connect: nothing to send for this platform`);
  process.exit(0);
}
if (!b) throw new Error(`No ${PLATFORM} build ${build} on App Store Connect`);
if (b.attributes.processingState !== 'VALID') throw new Error(`Build ${build} is ${b.attributes.processingState}, not VALID yet`);
if (b.attributes.expired) throw new Error(`Build ${build} has expired`);
const pre = found.included?.find((i) => i.type === 'preReleaseVersions' && i.id === b.relationships?.preReleaseVersion?.data?.id);
const versionString = pre?.attributes.version;
if (!versionString) throw new Error(`Build ${build}: no version found`);
console.log(`${app.attributes.name} · ${PLATFORM} · build ${build} = version ${versionString}${submit ? '' : ' · dry run'}`);

// Apple keeps one version in flight at a time.
const versions = (await api('GET', `/apps/${app.id}/appStoreVersions?filter[platform]=${PLATFORM}&limit=20`)).data;
const flying = versions.find((v) => IN_FLIGHT.includes(state(v)));
// This very version, still with Apple: only its release can change.
if (flying && flying.attributes.versionString === versionString && ['WAITING_FOR_REVIEW', 'IN_REVIEW'].includes(state(flying))) {
  console.log(`Version ${versionString} is ${state(flying)} (release: ${flying.attributes.releaseType})`);
  if (flying.attributes.releaseType === releaseType) {
    console.log(`Already ${releaseWord}: nothing to change`);
  } else if (submit) {
    await api('PATCH', `/appStoreVersions/${flying.id}`, { data: { type: 'appStoreVersions', id: flying.id, attributes: { releaseType } } });
    console.log(`✓ Now ${releaseWord}`);
  } else {
    console.log(`Would set: ${releaseWord}`);
  }
  process.exit(0);
}
if (flying) throw new Error(`Version ${flying.attributes.versionString} is ${state(flying)}: release or withdraw it first`);

let version = versions.find((v) => EDITABLE.includes(state(v)));
if (!version) {
  if (!submit) {
    console.log(`Would make version ${versionString} (none is being prepared)`);
  } else {
    version = (await api('POST', '/appStoreVersions', {
      data: {
        type: 'appStoreVersions',
        attributes: { platform: PLATFORM, versionString, releaseType },
        relationships: { app: { data: { type: 'apps', id: app.id } } },
      },
    })).data;
    console.log(`✓ Made version ${versionString}`);
  }
} else {
  console.log(`Version being prepared: ${version.attributes.versionString} (${state(version)})${version.attributes.versionString !== versionString ? ` → ${versionString}` : ''}`);
}

if (version && submit) {
  await api('PATCH', `/appStoreVersions/${version.id}`, {
    data: { type: 'appStoreVersions', id: version.id, attributes: { versionString, releaseType, copyright: `${new Date().getFullYear()} Cozy Pi` } },
  });
  await api('PATCH', `/appStoreVersions/${version.id}/relationships/build`, { data: { type: 'builds', id: b.id } });
  console.log(`✓ Version ${versionString}, build ${build}, ${releaseWord}`);
}

// What's New, in every language the version has (a new version copies them from the last).
if (version) {
  const locs = (await api('GET', `/appStoreVersions/${version.id}/appStoreVersionLocalizations?limit=50`)).data;
  for (const l of locs) {
    const text = whatsNew[l.attributes.locale];
    if (!text) {
      console.log(`  ${l.attributes.locale}: no whats_new in store/text`);
      continue;
    }
    if (l.attributes.whatsNew === text) continue;
    if (submit) await api('PATCH', `/appStoreVersionLocalizations/${l.id}`, { data: { type: 'appStoreVersionLocalizations', id: l.id, attributes: { whatsNew: text } } });
    console.log(`${submit ? '✓' : '  would write'} What's New · ${l.attributes.locale}`);
  }
  const missing = Object.keys(whatsNew).filter((loc) => !locs.some((l) => l.attributes.locale === loc));
  if (missing.length) console.log(`  Languages not on the version (left as they are): ${missing.join(', ')}`);
  const review = (await api('GET', `/appStoreVersions/${version.id}/appStoreReviewDetail`).catch(() => null))?.data;
  if (!review) console.log('  MISSING App Review Information on this version');
} else {
  console.log(`Would write What's New in ${Object.keys(whatsNew).length} languages`);
}

if (!submit) {
  console.log('Dry run: nothing sent. Add --submit to send it for review.');
  process.exit(0);
}

// Into one review submission, then sent.
const open = (await api('GET', `/reviewSubmissions?filter[app]=${app.id}&filter[platform]=${PLATFORM}&filter[state]=READY_FOR_REVIEW,UNRESOLVED_ISSUES`)).data?.[0];
const sub = open ?? (await api('POST', '/reviewSubmissions', {
  data: { type: 'reviewSubmissions', attributes: { platform: PLATFORM }, relationships: { app: { data: { type: 'apps', id: app.id } } } },
})).data;
try {
  await api('POST', '/reviewSubmissionItems', {
    data: {
      type: 'reviewSubmissionItems',
      relationships: {
        reviewSubmission: { data: { type: 'reviewSubmissions', id: sub.id } },
        appStoreVersion: { data: { type: 'appStoreVersions', id: version.id } },
      },
    },
  });
} catch (e) {
  // Already in this submission (a run that stopped half way): go on; anything else is shown.
  if (!/already|RELATIONSHIP\.UNIQUE|duplicate/i.test(String(e))) throw e;
}
await api('PATCH', `/reviewSubmissions/${sub.id}`, { data: { type: 'reviewSubmissions', id: sub.id, attributes: { submitted: true } } });
console.log(`✓ SENT FOR REVIEW: ${versionString} (build ${build}), ${releaseWord}`);
