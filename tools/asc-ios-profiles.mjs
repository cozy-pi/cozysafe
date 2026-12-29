/**
 * The App Store provisioning profiles of an iOS build: the app and its AutoFill extension
 * (app/ios/AutoFill), made through the App Store Connect API when they are not there yet:
 *
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-ios-profiles.mjs <main|beta> <out dir>
 *
 * Writes <out dir>/app.mobileprovision and <out dir>/autofill.mobileprovision.
 *
 * Registers each bundle id with the capabilities its entitlements use (the app: Associated
 * Domains, App Groups and AutoFill Credential Provider, which App Store Connect wants on
 * the app as well; the extension: App Groups and AutoFill Credential Provider),
 * then finds or makes an App Store profile with the team's distribution certificates.
 *
 * One step the API cannot do: putting the App Group on a bundle id. That is done once by
 * hand in the developer portal (Identifiers, the bundle id, App Groups, Configure). A
 * profile without the group is refused here with what to do, rather than failing later
 * in Xcode. testflight.yml runs this in a job of its own, so the key never sits next to
 * the build. Nothing but Node: no packages.
 */
import { writeFileSync, mkdirSync } from 'node:fs';
import { createPrivateKey, sign } from 'node:crypto';

const VARIANTS = {
  main: { app: 'com.cozypi.cozysafe', name: 'Cozy Safe', group: 'group.com.cozypi.cozysafe' },
  beta: { app: 'com.cozypi.cozysafe.beta', name: 'Cozy Safe Beta', group: 'group.com.cozypi.cozysafe.beta' },
};

const [variant, outDir] = process.argv.slice(2);
const { KEY_ID, ISSUER, KEY_B64 } = process.env;
const v = VARIANTS[variant];
if (!v || !outDir || !KEY_ID || !ISSUER || !KEY_B64) {
  console.error('Usage: KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-ios-profiles.mjs <main|beta> <out dir>');
  process.exit(2);
}

function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'ES256', kid: KEY_ID, typ: 'JWT' });
  const body = b64({ iss: ISSUER, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
  const key = createPrivateKey(Buffer.from(KEY_B64, 'base64').toString('utf8'));
  const sig = sign('sha256', Buffer.from(`${head}.${body}`), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  return `${head}.${body}.${sig}`;
}

const tk = token();
async function api(method, path, body) {
  const r = await fetch(`https://api.appstoreconnect.apple.com/v1${path}`, {
    method,
    headers: { Authorization: `Bearer ${tk}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`${method} ${path} → ${r.status}: ${text}`);
  return text ? JSON.parse(text) : {};
}

const certs = (await api('GET', '/certificates?filter[certificateType]=DISTRIBUTION,IOS_DISTRIBUTION&limit=200')).data;
if (!certs.length) throw new Error('No distribution certificate in this team');

/** Find or make one bundle id's profile; returns its bytes. */
async function profileFor({ identifier, name, capabilities, profileName }) {
  // The filter matches by prefix, so pick the exact one.
  let bundle = (await api('GET', `/bundleIds?filter[identifier]=${identifier}&limit=200`)).data
    .find((b) => b.attributes.identifier === identifier);
  if (!bundle) {
    bundle = (await api('POST', '/bundleIds', {
      data: { type: 'bundleIds', attributes: { identifier, name, platform: 'IOS' } },
    })).data;
    console.log(`Registered ${identifier}`);
  }
  const have = (await api('GET', `/bundleIds/${bundle.id}/bundleIdCapabilities`)).data
    .map((c) => c.attributes.capabilityType);
  let added = false;
  for (const capabilityType of capabilities) {
    if (have.includes(capabilityType)) continue;
    await api('POST', '/bundleIdCapabilities', {
      data: {
        type: 'bundleIdCapabilities',
        attributes: { capabilityType },
        relationships: { bundleId: { data: { type: 'bundleIds', id: bundle.id } } },
      },
    });
    added = true;
    console.log(`${identifier}: ${capabilityType} turned on`);
  }

  // A profile carries the entitlements of when it was made: remake it when a capability
  // was just added or when it lacks the group (put on the bundle id since).
  const hasGroup = (p) => Buffer.from(p.attributes.profileContent, 'base64').includes(v.group);
  const named = (await api('GET', `/profiles?filter[name]=${encodeURIComponent(profileName)}&limit=200`)).data
    .filter((p) => p.attributes.name === profileName);
  let profile = added ? undefined : named.find((p) => p.attributes.profileState === 'ACTIVE' && hasGroup(p));
  if (!profile) {
    for (const p of named) await api('DELETE', `/profiles/${p.id}`);
    profile = (await api('POST', '/profiles', {
      data: {
        type: 'profiles',
        attributes: { name: profileName, profileType: 'IOS_APP_STORE' },
        relationships: {
          bundleId: { data: { type: 'bundleIds', id: bundle.id } },
          certificates: { data: certs.map((c) => ({ type: 'certificates', id: c.id })) },
        },
      },
    })).data;
    console.log(`Made the profile "${profileName}"`);
  } else {
    console.log(`Profile "${profileName}" is active`);
  }
  if (!hasGroup(profile)) {
    throw new Error(`${identifier} has no App Group ${v.group}: in the developer portal, Identifiers → ${identifier} → App Groups → Configure, tick ${v.group}, save; then run this again.`);
  }
  console.log(`  expires ${profile.attributes.expirationDate}`);
  return Buffer.from(profile.attributes.profileContent, 'base64');
}

mkdirSync(outDir, { recursive: true });
writeFileSync(`${outDir}/app.mobileprovision`, await profileFor({
  identifier: v.app,
  name: v.name,
  capabilities: ['ASSOCIATED_DOMAINS', 'APP_GROUPS', 'AUTOFILL_CREDENTIAL_PROVIDER'],
  profileName: `${v.name} App Store (CI API)`,
}));
writeFileSync(`${outDir}/autofill.mobileprovision`, await profileFor({
  identifier: `${v.app}.autofill`,
  name: `${v.name} AutoFill`,
  capabilities: ['APP_GROUPS', 'AUTOFILL_CREDENTIAL_PROVIDER'],
  profileName: `${v.name} AutoFill App Store (CI API)`,
}));
console.log(`Written to ${outDir}`);
