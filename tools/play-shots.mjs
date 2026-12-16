/**
 * Google Play's screenshots from the ones tools/store-shots renders (owner 2026-12-08):
 *
 *   node tools/play-shots.mjs <service-account.json> <dir> [--write]
 *
 * <dir>: app/test/store, or the `store-shots` artifact of a release (shots.yml). English on
 * en-US, Vietnamese on vi: phone (play-*, 1080x1920) and 10-inch tablet (ipad-*). Every
 * other language's are removed, so it shows the default language's (en-US), as Play does
 * for a listing without its own. In store/README.md's order. Without --write it only says
 * what it would do. The listing changes when the edit is committed (Google may review it).
 */
import { existsSync, readFileSync } from 'node:fs';
import { join } from 'node:path';
import { createSign } from 'node:crypto';

const PKG = 'com.cozypi.cozysafe';
const SCREENS = ['library', 'home', 'passwords', 'photo', 'notes', 'files', 'sync', 'lock', 'voice', 'settings'];
const MODE = 'light';
const MAX = 8; // Google Play takes at most 8 a kind: the first ones
const KINDS = [['phoneScreenshots', 'play'], ['tenInchScreenshots', 'ipad']];

const [keyPath, dir] = process.argv.slice(2);
const write = process.argv.includes('--write');
if (!keyPath || !dir) {
  console.error('Usage: node tools/play-shots.mjs <service-account.json> <dir> [--write]');
  process.exit(2);
}
const sa = JSON.parse(readFileSync(keyPath, 'utf8'));

async function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'RS256', typ: 'JWT' });
  const body = b64({
    iss: sa.client_email,
    scope: 'https://www.googleapis.com/auth/androidpublisher',
    aud: 'https://oauth2.googleapis.com/token',
    iat: now,
    exp: now + 3600,
  });
  const sig = createSign('RSA-SHA256').update(`${head}.${body}`).sign(sa.private_key).toString('base64url');
  const r = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({ grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: `${head}.${body}.${sig}` }),
  });
  const j = await r.json();
  if (!j.access_token) throw new Error(`No access token: ${JSON.stringify(j)}`);
  return j.access_token;
}

const tk = await token();
const BASE = `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/${PKG}`;
const UPLOAD = `https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/${PKG}`;
async function api(method, url, body, type) {
  const r = await fetch(url.startsWith('http') ? url : BASE + url, {
    method,
    headers: { Authorization: `Bearer ${tk}`, ...(body ? { 'Content-Type': type ?? 'application/json' } : {}) },
    body: body && !type ? JSON.stringify(body) : body,
  });
  const text = await r.text();
  if (!r.ok) throw new Error(`${method} ${url} → ${r.status}: ${text}`);
  return text ? JSON.parse(text) : {};
}

const files = (device, lang) => SCREENS.map((n) => join(dir, `${device}-${n}-${lang}-${MODE}.png`)).filter((f) => existsSync(f)).slice(0, MAX);
for (const [, device] of KINDS) {
  if (!files(device, 'en').length) throw new Error(`No ${device} screenshots in ${dir}`);
}

const edit = await api('POST', '/edits');
const E = `/edits/${edit.id}`;
const { listings = [] } = await api('GET', `${E}/listings`);
for (const { language } of listings) {
  const lang = language === 'en-US' ? 'en' : language === 'vi' || language === 'vi-VN' ? 'vi' : null;
  for (const [kind, device] of KINDS) {
    if (!lang) {
      const { images = [] } = await api('GET', `${E}/listings/${language}/${kind}`);
      if (!images.length) continue;
      if (write) await api('DELETE', `${E}/listings/${language}/${kind}`);
      console.log(`${write ? '✓ removed' : '  would remove'} ${kind} of ${language} (shows en-US's)`);
      continue;
    }
    const list = files(device, lang);
    if (!write) {
      console.log(`  would put ${list.length} ${kind} on ${language}`);
      continue;
    }
    await api('DELETE', `${E}/listings/${language}/${kind}`);
    for (const f of list) await api('POST', `${UPLOAD}${E}/listings/${language}/${kind}?uploadType=media`, readFileSync(f), 'image/png');
    console.log(`✓ ${list.length} ${kind} on ${language}`);
  }
}
if (write) {
  await api('POST', `${E}:commit`);
  console.log('Committed: the listing shows them once Google has looked (if it reviews the change).');
} else {
  await api('DELETE', E);
  console.log('Dry run: nothing changed. Add --write to put them on the listing.');
}
