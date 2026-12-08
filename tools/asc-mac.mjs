/**
 * What the Mac App Store build needs from App Store Connect, through its API:
 *
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-mac.mjs status
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-mac.mjs installer-cert <csr.pem> <out.cer>
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-mac.mjs profile <out.provisionprofile>
 *   KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-mac.mjs mac-version <x.y.z>
 *
 * mac-version: gives the app its macOS platform, by making its first Mac App Store version
 * (altool refuses a Mac upload until the app has one: "Cannot determine the Apple ID from
 * Bundle ID … and platform MAC_OS", 1.1.0).
 * status: how com.cozypi.cozysafe is registered (iOS only, or iOS and macOS), the team's
 * signing certificates, the Mac App Store profile, the app's platforms. Changes nothing.
 * installer-cert: makes a "Mac Installer Distribution" certificate (signs the .pkg sent to
 * the Mac App Store) from a certificate request whose private key never left the owner's
 * computer; writes the certificate, which is not a secret.
 * profile: finds or makes the Mac App Store provisioning profile of the app (one bundle id
 * with the iPhone app, so both are one App Store page); not a secret either.
 * Nothing but Node: no packages.
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { createPrivateKey, sign } from 'node:crypto';

const BUNDLE_ID = 'com.cozypi.cozysafe';
const PROFILE_NAME = 'Cozy Safe Mac App Store (CI)';

const [cmd, a1, a2] = process.argv.slice(2);
const { KEY_ID, ISSUER, KEY_B64 } = process.env;
if (!KEY_ID || !ISSUER || !KEY_B64 || !['status', 'installer-cert', 'profile', 'mac-version'].includes(cmd)) {
  console.error('Usage: KEY_ID=… ISSUER=… KEY_B64=… node tools/asc-mac.mjs status | installer-cert <csr> <out.cer> | profile <out>');
  process.exit(2);
}

const key = createPrivateKey(Buffer.from(KEY_B64, 'base64').toString('utf8'));
function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'ES256', kid: KEY_ID, typ: 'JWT' });
  const body = b64({ iss: ISSUER, iat: now, exp: now + 600, aud: 'appstoreconnect-v1' });
  const sig = sign('sha256', Buffer.from(`${head}.${body}`), { key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  return `${head}.${body}.${sig}`;
}
async function api(method, path, body) {
  const r = await fetch(`https://api.appstoreconnect.apple.com/v1${path}`, {
    method,
    headers: { Authorization: `Bearer ${token()}`, ...(body ? { 'Content-Type': 'application/json' } : {}) },
    body: body ? JSON.stringify(body) : undefined,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`${method} ${path} → ${r.status}: ${text}`);
  return text ? JSON.parse(text) : {};
}

const bundle = (await api('GET', `/bundleIds?filter[identifier]=${BUNDLE_ID}&limit=200`)).data
  .find((b) => b.attributes.identifier === BUNDLE_ID);
if (!bundle) throw new Error(`${BUNDLE_ID} is not registered`);

if (cmd === 'status') {
  console.log(`Bundle id ${BUNDLE_ID}: platform ${bundle.attributes.platform}`);
  const caps = (await api('GET', `/bundleIds/${bundle.id}/bundleIdCapabilities`)).data;
  console.log(`  capabilities: ${caps.map((c) => c.attributes.capabilityType).join(', ') || 'none'}`);
  const certs = (await api('GET', '/certificates?limit=200')).data;
  for (const c of certs) {
    console.log(`Certificate ${c.attributes.certificateType} · ${c.attributes.displayName ?? c.attributes.name} · expires ${c.attributes.expirationDate?.slice(0, 10)}`);
  }
  const profiles = (await api('GET', `/bundleIds/${bundle.id}/profiles?limit=200`)).data;
  for (const p of profiles) console.log(`Profile ${p.attributes.profileType} · ${p.attributes.name} · ${p.attributes.profileState}`);
  const app = (await api('GET', `/apps?filter[bundleId]=${BUNDLE_ID}`)).data.find((x) => x.attributes.bundleId === BUNDLE_ID);
  if (app) {
    const versions = (await api('GET', `/apps/${app.id}/appStoreVersions?limit=20`)).data;
    const platforms = [...new Set(versions.map((v) => v.attributes.platform))];
    console.log(`App ${app.attributes.name}: versions on ${platforms.join(', ')}`);
  }
} else if (cmd === 'mac-version') {
  const app = (await api('GET', `/apps?filter[bundleId]=${BUNDLE_ID}`)).data.find((x) => x.attributes.bundleId === BUNDLE_ID);
  const have = (await api('GET', `/apps/${app.id}/appStoreVersions?filter[platform]=MAC_OS&limit=5`)).data;
  if (have.length) {
    console.log(`The app has macOS already: ${have.map((v) => `${v.attributes.versionString} ${v.attributes.appStoreState}`).join(', ')}`);
  } else {
    const v = (await api('POST', '/appStoreVersions', {
      data: {
        type: 'appStoreVersions',
        attributes: { platform: 'MAC_OS', versionString: a1, releaseType: 'AFTER_APPROVAL' },
        relationships: { app: { data: { type: 'apps', id: app.id } } },
      },
    })).data;
    console.log(`Made Mac App Store version ${v.attributes.versionString} (${v.attributes.appStoreState}): the app now has macOS`);
  }
} else if (cmd === 'installer-cert') {
  const csr = readFileSync(a1, 'utf8');
  const cert = (await api('POST', '/certificates', {
    data: { type: 'certificates', attributes: { certificateType: 'MAC_INSTALLER_DISTRIBUTION', csrContent: csr } },
  })).data;
  writeFileSync(a2, Buffer.from(cert.attributes.certificateContent, 'base64'));
  console.log(`Made ${cert.attributes.certificateType} "${cert.attributes.name}", expires ${cert.attributes.expirationDate?.slice(0, 10)}, written to ${a2}`);
} else {
  const named = (await api('GET', `/profiles?filter[name]=${encodeURIComponent(PROFILE_NAME)}&limit=200`)).data
    .filter((p) => p.attributes.name === PROFILE_NAME);
  let profile = named.find((p) => p.attributes.profileState === 'ACTIVE');
  if (!profile) {
    for (const p of named) await api('DELETE', `/profiles/${p.id}`);
    // Apple Distribution certificates sign for every platform.
    const certs = (await api('GET', '/certificates?filter[certificateType]=DISTRIBUTION&limit=200')).data;
    if (!certs.length) throw new Error('No Apple Distribution certificate in this team');
    profile = (await api('POST', '/profiles', {
      data: {
        type: 'profiles',
        attributes: { name: PROFILE_NAME, profileType: 'MAC_APP_STORE' },
        relationships: {
          bundleId: { data: { type: 'bundleIds', id: bundle.id } },
          certificates: { data: certs.map((c) => ({ type: 'certificates', id: c.id })) },
        },
      },
    })).data;
    console.log(`Made the profile "${PROFILE_NAME}" (${certs.length} certificate(s))`);
  } else {
    console.log(`Profile "${PROFILE_NAME}" is active`);
  }
  writeFileSync(a1, Buffer.from(profile.attributes.profileContent, 'base64'));
  console.log(`Written to ${a1}, expires ${profile.attributes.expirationDate}`);
}
