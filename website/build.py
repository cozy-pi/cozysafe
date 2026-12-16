#!/usr/bin/env python3
"""Build safe.cozypi.com in 45 languages, the same way as Flip Match's public pages.

English lives at / and /privacy.html; every other language at /<code>/ and
/<code>/privacy.html, so search engines can read each version. Each page lists
all versions (hreflang + x-default), the sitemap lists them with alternates,
and only the English pages redirect a visitor whose saved choice (localStorage
`cs.lang`) or browser language is another one (?lang=en stops that).

Copy is in i18n/<code>.json (en.json is the source). The build fails when a
translation misses a key or a placeholder.

The privacy page must match what the app and site actually do. If the app ever
sends anything anywhere, update it (all languages, new UPDATED date) and the
Google Play Data safety form.

Style follows the app's unlock screen (docs/ui.md, design "B2"): vault green,
blurred protected items behind, gold index. The unlock card in the hero is an
HTML illustration of the design, not a screenshot. Edit the copy in i18n/, run
`python3 website/build.py`; website.yml deploys it from main (by hand: wrangler.jsonc).
"""
import hashlib, json, os, re

HERE = os.path.dirname(os.path.abspath(__file__))
BASE = 'https://github.com/cozy-pi/cozysafe/releases/latest/download/'
REPO = 'https://github.com/cozy-pi/cozysafe'
SITE = 'https://safe.cozypi.com'
UPDATED = '2026-11-16'  # privacy policy date
# The app's pages on the stores. LIVE turns the site from "preview" to "on the stores":
# set it the day both stores have approved 1.0.0 (docs/release-public.md), not before
# (the links answer "not found" until then).
LIVE = True
# Google Play went public first (2026-11-22); the App Store followed on 2026-12-01.
PLAY_LIVE = True
APP_STORE = 'https://apps.apple.com/app/id6824510222'
GOOGLE_PLAY = 'https://play.google.com/store/apps/details?id=com.cozypi.cozysafe'
# The desktop stores (owner 2026-12-08): turn on once the app is live there. Then the
# macOS and Windows cards show the store's badge first and the file below it, as Android does.
MAC_STORE_LIVE = False
MS_STORE_LIVE = True
MICROSOFT_STORE = 'https://apps.microsoft.com/detail/9NZHG0HD85G2'

# Same list and order as Flip Match (lib/i18n.ts NGON_NGU); cozypi.com uses the same codes.
LANGS = [
    ('en', 'English'), ('es', 'Español'), ('pt', 'Português (Brasil)'), ('ca', 'Català'),
    ('fr', 'Français'), ('de', 'Deutsch'), ('it', 'Italiano'), ('nl', 'Nederlands'),
    ('sv', 'Svenska'), ('da', 'Dansk'), ('nb', 'Norsk'), ('fi', 'Suomi'), ('pl', 'Polski'),
    ('cs', 'Čeština'), ('sk', 'Slovenčina'), ('sl', 'Slovenščina'), ('hr', 'Hrvatski'),
    ('ro', 'Română'), ('hu', 'Magyar'), ('el', 'Ελληνικά'), ('tr', 'Türkçe'),
    ('uk', 'Українська'), ('ru', 'Русский'), ('ar', 'العربية'), ('he', 'עברית'), ('ur', 'اردو'),
    ('hi', 'हिन्दी'), ('mr', 'मराठी'), ('bn', 'বাংলা'), ('pa', 'ਪੰਜਾਬੀ'), ('gu', 'ગુજરાતી'),
    ('or', 'ଓଡ଼ିଆ'), ('ta', 'தமிழ்'), ('te', 'తెలుగు'), ('kn', 'ಕನ್ನಡ'), ('ml', 'മലയാളം'),
    ('ms', 'Bahasa Melayu'), ('fil', 'Filipino'), ('id', 'Bahasa Indonesia'), ('th', 'ไทย'),
    ('ja', '日本語'), ('ko', '한국어'), ('zh', '简体中文'), ('zh-TW', '繁體中文'), ('vi', 'Tiếng Việt'),
]
IDS = [c for c, _ in LANGS]
HTML_LANG = {'pt': 'pt-BR', 'zh': 'zh-CN'}  # hreflang / <html lang>
RTL = {'ar', 'he', 'ur'}  # <html dir="rtl">; style.css uses logical sides (inline-start/end)
# Public URL of each page. Cloudflare serves privacy.html at /privacy (it 307s the .html form),
# so canonical, hreflang and the sitemap use the final address.
PAGES = {'home': '', 'privacy': 'privacy', 'feedback': 'feedback'}


def load():
    def shape(x):
        if isinstance(x, dict):
            return {k: shape(v) for k, v in x.items()}
        if isinstance(x, list):
            return [shape(v) for v in x]
        return sorted(set(re.findall(r'\{[A-Z]+\}|\{p\}|</?[a-z]+', x)))
    texts = {c: json.load(open(os.path.join(HERE, 'i18n', f'{c}.json'), encoding='utf-8')) for c in IDS}
    want = shape(texts['en'])
    for c, t in texts.items():
        if shape(t) != want:
            raise SystemExit(f'i18n/{c}.json: keys, list lengths, placeholders or tags differ from en.json')
    return texts


def path(lang, page):
    return ('/' if lang == 'en' else f'/{lang}/') + PAGES[page]


def head_common(lang, page, css):
    root = '' if lang == 'en' else '../'
    alts = ''.join(f'<link rel="alternate" hreflang="{HTML_LANG.get(c, c)}" href="{SITE}{path(c, page)}">\n' for c in IDS)
    alts += f'<link rel="alternate" hreflang="x-default" href="{SITE}{path("en", page)}">\n'
    # English pages only: send the visitor to their language before anything paints.
    redirect = '' if lang != 'en' else f'''<script>
(function () {{
  var ids = {json.dumps(IDS)}, q = new URLSearchParams(location.search).get('lang'), want = null;
  try {{ if (q && ids.indexOf(q) >= 0) localStorage.setItem('cs.lang', q); want = localStorage.getItem('cs.lang'); }} catch (e) {{}}
  if (q === 'en') return;
  if (!want || ids.indexOf(want) < 0) {{
    want = 'en';
    var ls = navigator.languages || [navigator.language || 'en'];
    for (var i = 0; i < ls.length; i++) {{
      var tag = String(ls[i]).toLowerCase();
      if (/^zh-(hant|tw|hk|mo)\\b/.test(tag)) {{ want = 'zh-TW'; break; }}
      var c = tag.split('-')[0];
      if (ids.indexOf(c) >= 0) {{ want = c; break; }}
    }}
  }}
  if (want !== 'en') location.replace('/' + want + '/{PAGES[page]}' + location.hash);
}})();
</script>
'''
    return (f'<link rel="canonical" href="{SITE}{path(lang, page)}">\n{alts}{redirect}'
            f'<link rel="icon" href="{root}favicon.svg" type="image/svg+xml">\n'
            f'<link rel="apple-touch-icon" href="{root}apple-touch-icon.png">\n'
            f'<link rel="stylesheet" href="{root}style.css?v={css}">')


def lang_menu(lang, page, label):
    """The language menu (owner 2026-12-08: the system's list looked bad): a button that
    drops a panel of links under it, the page's colours, the current language ticked.
    <details> opens it without JavaScript; the script only closes it on a click elsewhere
    or Esc, and remembers the choice (cs.lang) as the old <select> did."""
    cur = dict(LANGS).get(lang, lang)
    items = ''.join(
        f'<li><a href="{path(c, page)}{"?lang=en" if c == "en" else ""}" hreflang="{HTML_LANG.get(c, c)}" lang="{HTML_LANG.get(c, c)}"'
        f' data-l="{c}"{" aria-current=page" if c == lang else ""}>{n}</a></li>' for c, n in LANGS)
    globe = ('<svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">'
             '<circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/></svg>')
    chev = ('<svg class="chev" width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="3" '
            'stroke-linecap="round" aria-hidden="true"><path d="M6 9l6 6 6-6"/></svg>')
    return (f'<details class="lang"><summary aria-label="{label}: {cur}">{globe}<span>{cur}</span>{chev}</summary>'
            f'<ul role="list">{items}</ul></details>'
            '<script>(function(){var d=document.currentScript.previousElementSibling;'
            "d.addEventListener('click',function(e){var a=e.target.closest('a[data-l]');"
            "if(a){try{localStorage.setItem('cs.lang',a.dataset.l)}catch(x){}}});"
            "document.addEventListener('click',function(e){if(d.open&&!d.contains(e.target))d.open=false});"
            "document.addEventListener('keydown',function(e){if(e.key==='Escape'&&d.open){d.open=false;d.querySelector('summary').focus()}})"
            '})()</script>')

# Stroke icons (24×24)
I = {
    'lock': '<rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/>',
    'key': '<circle cx="8" cy="15" r="4"/><path d="M11 12l9-9M17 6l3 3M15 8l2 2"/>',
    'code': '<path d="M8 8l-5 4 5 4M16 8l5 4-5 4M14 4l-4 16"/>',
    'faceid': '<path d="M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M20 16v2a2 2 0 0 1-2 2h-2M8 20H6a2 2 0 0 1-2-2v-2"/><path d="M9 9v1M15 9v1M12 9v4h-1M9 15.5a4 4 0 0 0 6 0"/>',
    # A laptop and a desktop screen, not Apple's or Microsoft's logos: neither may be used
    # without their permission (2026-12-08). Linux's penguin and Android's robot are free to use.
    'laptop': '<rect x="4" y="5" width="16" height="11" rx="1.5"/><path d="M2 19h20"/>',
    'monitor': '<rect x="3" y="4" width="18" height="12" rx="2"/><path d="M9 20h6M12 16v4"/>',
    'linux': '<path d="M12 3c-2.5 0-3.5 2.5-3.5 5 0 1.5-1.5 3-2.5 5-1 2-1 4 .5 5s2.5 0 3.5 1c.7.6 1.3 1 2 1s1.3-.4 2-1c1-1 2-.1 3.5-1s1.5-3 .5-5-2.5-3.5-2.5-5c0-2.5-1-5-3.5-5z"/><path d="M10.5 8h.01M13.5 8h.01"/>',
    'android': '<path d="M5 10h14v7a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2z"/><path d="M8 10a4 4 0 0 1 8 0M8 5l1.5 2.5M16 5l-1.5 2.5M3 11v5M21 11v5"/>',
    'iphone': '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M11 18.5h2"/>',
    'noserver': '<path d="M2 2l20 20M5.8 5.8A7 7 0 0 0 9 19h8.5a4.5 4.5 0 0 0 1.3-.2M21.5 16.5A4.5 4.5 0 0 0 17.5 10h-1.8A7 7 0 0 0 10 5.1"/>',
    'eye': '<path d="M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/><path d="M4 20L20 4"/>',
    'backup': '<path d="M12 3v10M8 9l4 4 4-4"/><rect x="4" y="15" width="16" height="6" rx="2"/><path d="M8 18h.01"/>',
    'download': '<path d="M12 4v11M7 10l5 5 5-5"/><path d="M5 20h14"/>',
    'mail': '<rect x="3" y="5" width="18" height="14" rx="2.5"/><path d="M3.5 7.5l8.5 6 8.5-6"/>',
    'bug': '<path d="M8.5 9a3.5 3.5 0 0 1 7 0v5a3.5 3.5 0 0 1-7 0z"/><path d="M12 11v7M4 11h4.5M15.5 11H20M4.5 17h4M15.5 17h4M9.5 5l1.2 1.6M14.5 5l-1.2 1.6"/>',
    'copy': '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15V5a2 2 0 0 1 2-2h10"/>',
    'list': '<path d="M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01"/>',
    'image': '<rect x="3" y="4" width="18" height="16" rx="2.5"/><circle cx="9" cy="10" r="2"/><path d="M21 16l-5-5-8.5 9"/>',
    'arrow': '<path d="M5 12h14M13 6l6 6-6 6"/>',
}

# GitHub's mark (Octicons, MIT), filled, on the links to the source on GitHub: GitHub lets
# its logo point to a project on GitHub (owner 2026-12-08).
def gh(size=18):
    return (f'<svg width="{size}" height="{size}" viewBox="0 0 16 16" fill="currentColor" aria-hidden="true">'
            '<path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0016 8c0-4.42-3.58-8-8-8z"/></svg>')


def ic(name, size=24, sw=2):
    return (f'<svg width="{size}" height="{size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="{sw}" '
            f'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{I[name]}</svg>')


DIAL = ('<svg viewBox="0 0 1024 1024" aria-hidden="true"><circle class="ring" cx="512" cy="530" r="292" fill="none" stroke-width="60"/>'
        '<circle class="core" cx="512" cy="530" r="112"/><rect x="488" y="168" width="48" height="150" rx="24" fill="#D9A53F"/></svg>')

# Blurred collage of protected items: CSS shapes only, never real data.
COLLAGE = '<div class="collage" aria-hidden="true">' + ''.join(
    f'<i class="{k}"></i>' for k in (['ph', 'doc', 'id', 'rc', 'doc', 'ph', 'id', 'doc', 'rc'] * 5)) + '</div>'

# Screenshots (website/shots.sh renders and converts them): device, screen, display width
# in CSS px. Sizes are the device's window in points (app/test/website_shots_test.dart).
SHOTS = [
    ('iphone', 'lock', 240), ('iphone', 'library', 240), ('iphone', 'notes', 240),
    ('iphone', 'voice', 240), ('iphone', 'files', 240), ('iphone', 'settings', 240),  # six: a 3x2 grid; no 'group' (hidden in the app)
    ('ipad', 'notes', 360), ('android', 'voice', 200),
]
DEVICE_SIZE = {'iphone': (390, 844), 'android': (412, 915), 'ipad': (820, 1180), 'mac': (1200, 760)}


def shot(device, screen, lang, alt, width):
    """A screenshot from the app's dark mode, to sit on the black page (owner 2026-10-27), 1x and 2x."""
    lg = 'vi' if lang == 'vi' else 'en'  # the app speaks English and Vietnamese
    w, h = DEVICE_SIZE[device]
    f = lambda mode, r: f'/img/s/{device}-{screen}-{lg}-{mode}-{r}.webp'
    return (f'<img src="{f("dark", "1x")}" srcset="{f("dark", "1x")} 1x, {f("dark", "2x")} 2x" '
            f'width="{width}" height="{round(width * h / w)}" alt="{alt}" loading="lazy" decoding="async">')


# Computers again (owner 2026-10-28), now that the desktop app has its own wide layout,
# Google Drive and Touch ID; taken off on 2026-10-27 while it was the phone's screen made
# bigger.
PLATFORMS = [
    ('android', 'Android', 'CozySafe-android.apk', 'andr'),
    ('laptop', 'macOS', 'CozySafe-macos.dmg', 'mac'),
    ('monitor', 'Windows', 'CozySafe-windows-x64.zip', 'win'),
    ('linux', 'Linux', 'CozySafe-linux-x64.tar.gz', 'lin'),
]


def page(lang, texts, css):
    t = {k: (v.replace('{BASE}', BASE).replace('{REPO}', REPO) if isinstance(v, str) else v)
         for k, v in texts[lang]['home'].items()}
    root = '' if lang == 'en' else '../'
    plain = lambda x: re.sub(r'<[^>]+>', '', x).replace('"', '&quot;')
    phones = ''.join(
        f'<figure class="shot"><div class="frame phone">{shot("iphone", s, lang, plain(t["s_" + s]), 240)}</div>'
        f'<figcaption>{t["s_" + s]}</figcaption></figure>'
        for d, s, _ in SHOTS if d == 'iphone')
    devices = ''.join(
        f'<figure class="dev dev-{d}"><div class="frame {d}">{"<i class=lights></i>" if d == "mac" else ""}'
        f'{shot(d, s, lang, plain(t["d_" + d]), w)}</div><figcaption>{t["d_" + d]}</figcaption></figure>'
        for d, s, w in SHOTS if d != 'iphone')
    li = lambda items: ''.join(f'<li>{x}</li>' for x in items)
    # The stores' own badges (owner 2026-12-08), as Apple and Google allow: unchanged, linking
    # to this app, with their trademark line under the cards. Google Play's in the page's
    # language; Apple's English one (its localized ones are no longer published).
    gp_badge = f'{root}img/badges/google-play-{lang}.png'
    def card(icon, name, f, key):
        if (LIVE or PLAY_LIVE) and key == 'andr':  # Google Play first, the signed APK as the second way
            return (f'<div class="dl"><div class="os">{ic(icon, 30)}{name}</div><p>{t["andr_store"]}</p>'
                    f'<a class="badge" href="{GOOGLE_PLAY}"><img class="gp" src="{gp_badge}" alt="Get it on Google Play" height="70"></a>'
                    f'<small><a class="apk" href="{BASE}{f}" title="{f}">{ic("download", 14)}{t["apk"]}</a></small></div>')
        store = {'mac': (MAC_STORE_LIVE, APP_STORE, f'{root}img/badges/mac-app-store.svg', 'Download on the Mac App Store', ''),
                 'win': (MS_STORE_LIVE, MICROSOFT_STORE, f'{root}img/badges/microsoft-{lang}.svg', 'Get it from Microsoft', ' ms')}.get(key)
        if store and store[0]:  # the store first, the signed file as the second way
            live, url, img, alt, cls = store
            return (f'<div class="dl"><div class="os">{ic(icon, 30)}{name}</div><p>{t[key + "_store"]}</p>'
                    f'<a class="badge" href="{url}"><img class="{cls.strip()}" src="{img}" alt="{alt}" height="48"></a>'
                    f'<small><a class="apk" href="{BASE}{f}" title="{f}">{ic("download", 14)}{f}</a></small></div>')
        return (f'<div class="dl"><div class="os">{ic(icon, 30)}{name}</div><p>{t[key]}</p>'
                f'<a class="get" href="{BASE}{f}">{ic(icon, 20)}{t["get"]}</a><small title="{f}">{f}</small></div>')
    # iPhone, Android, then the computers (owner 2026-11-17).
    if LIVE:
        cards = (f'<div class="dl"><div class="os">{ic("iphone", 30)}iPhone</div><p>{t["ios_store"]}</p>'
                 f'<a class="badge" href="{APP_STORE}"><img src="{root}img/badges/app-store.svg" alt="Download on the App Store" height="48"></a>'
                 f'<small aria-hidden="true">&nbsp;</small></div>')
    else:
        cards = (f'<div class="dl soon"><div class="os">{ic("iphone", 30)}iPhone</div><p>{t["ios"]}</p>'
                 f'<span class="get">{t["soon"]}</span><small aria-hidden="true">&nbsp;</small></div>')
    cards += ''.join(card(*p) for p in PLATFORMS)
    # The main button on a phone: the store once the app is there, the APK until then.
    android_to = GOOGLE_PLAY if (LIVE or PLAY_LIVE) else BASE + 'CozySafe-android.apk'
    ios_to = f"p = 'iPhone'; to = '{APP_STORE}';" if LIVE else 'return;'
    studio = 'https://cozypi.com/' + ('' if lang == 'en' else f'{lang}/')
    return f'''<!doctype html>
<html lang="{HTML_LANG.get(lang, lang)}"{' dir="rtl"' if lang in RTL else ''}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{t['title']}</title>
<meta name="description" content="{t['desc']}">
<meta name="theme-color" content="#000000">
<meta property="og:title" content="{t['title']}">
<meta property="og:description" content="{t['desc']}">
<meta property="og:url" content="{SITE}{path(lang, 'home')}">
<meta property="og:image" content="{SITE}/icon-512.png">
<meta property="og:locale" content="{HTML_LANG.get(lang, lang).replace('-', '_')}">
{head_common(lang, 'home', css)}
</head>
<body>
<header class="hero">
  {COLLAGE}
  <div class="veil"></div>
  <div class="wrap">
    <div class="top">
      <a class="brand" href="./"><img src="{root}icon-512.png" alt="" width="32" height="32">Cozy Safe</a>
      <nav><a class="hide-sm" href="#how">{t['nav_how']}</a><a href="#download">{t['nav_dl']}</a><a class="hide-sm gh" href="{REPO}">{gh(16)}{t['nav_src']}</a></nav>{lang_menu(lang, 'home', texts[lang]['lang_label'])}
    </div>
    <div class="hero-grid">
      <div>
        <h1>{t['h1']}</h1>
        <p class="lead">{t['lead']}</p>
        <div class="cta">
          <a class="btn btn-gold" id="primary" href="#download">{ic('download', 20)}<span>{t['btn']}</span></a>
          <a class="btn btn-ghost" href="{REPO}">{gh(20)}{t['btn_src']}</a>
        </div>
      </div>
      <div class="unlock" role="img" aria-label="{t['unlock']}">
        <div class="knob">{DIAL}</div>
        <strong>{t['unlock']}</strong>
        <span class="field">••••••••••••</span>
        <span class="go">{ic('lock', 18)}{t['unlock']}</span>
        <span class="bio">{ic('faceid', 20)}{t['unlock_bio']}</span>
      </div>
    </div>
  </div>
</header>
<main class="wrap">
  <section class="block" id="download" aria-labelledby="h-dl">
    <h2 id="h-dl">{t['h_dl']}</h2>
    <p class="section-lead">{t['p_dl']}</p>
    <div class="downloads">{cards}</div>
    <p class="verify">{t['verify']}</p>
    <p class="tm">Apple, iPhone{", iPad and Mac" if MAC_STORE_LIVE else " and iPad"} are trademarks of Apple Inc., registered in the U.S. and other countries; App Store{" and Mac App Store are service marks" if MAC_STORE_LIVE else " is a service mark"} of Apple Inc. Google Play and the Google Play logo are trademarks of Google LLC.{" Microsoft and the Microsoft Store logo are trademarks of the Microsoft group of companies." if MS_STORE_LIVE else ""}</p>
  </section>
  <section class="block" id="tour" aria-labelledby="h-see">
    <h2 id="h-see">{t['h_see']}</h2>
    <p class="section-lead">{t['p_see']}</p>
    <div class="shots">{phones}</div>
    <h3 class="sub">{t['h_dev']}</h3>
    <div class="devices">{devices}</div>
  </section>
  <section class="block" id="how" aria-labelledby="h-how">
    <h2 id="h-how">{t['h_how']}</h2>
    <p class="section-lead">{t['p_how']}</p>
    <div class="features">
      <div class="feat"><div class="ic">{ic('lock', 24)}</div><h3>{t['c1h']}</h3><p>{t['c1p']}</p></div>
      <div class="feat"><div class="ic">{ic('key', 24)}</div><h3>{t['c2h']}</h3><p>{t['c2p']}</p></div>
      <div class="feat"><div class="ic">{ic('noserver', 24)}</div><h3>{t['c4h']}</h3><p>{t['c4p']}</p></div>
      <div class="feat"><div class="ic">{ic('eye', 24)}</div><h3>{t['c5h']}</h3><p>{t['c5p']}</p></div>
      <div class="feat"><div class="ic">{ic('backup', 24)}</div><h3>{t['c6h']}</h3><p>{t['c6p']}</p></div>
      <div class="feat"><div class="ic">{ic('code', 24)}</div><h3>{t['c3h']}</h3><p>{t['c3p']}</p></div>
    </div>
  </section>
  <section class="block" aria-labelledby="h-lim">
    <h2 id="h-lim">{t['h_lim']}</h2>
    <div class="limits" style="margin-top:24px">
      <div class="limit"><h3>{t['l1h']}</h3><ul>{li(t['l1'])}</ul></div>
      <div class="limit"><h3>{t['l2h']}</h3><ul>{li(t['l2'])}</ul></div>
    </div>
  </section>
</main>
<footer>
  <div class="wrap">
    <a class="brand" href="./"><img src="{root}icon-512.png" alt="" width="28" height="28">Cozy Safe</a>
    <span>{t['f_by']} <a href="{studio}">Cozy Pi</a></span>
    <a class="gh" href="{REPO}">{gh(15)}{t['f_src']}</a>
    <span>{t['f_lic']}</span>
    <a href="privacy">{t['f_priv']}</a>
    <a href="feedback">{t['f_fb']}</a>
    <a href="mailto:support@cozypi.com">support@cozypi.com</a>
  </div>
</footer>
<script>
// Point the main button at the file for this device; without JS it jumps to the cards.
(function () {{
  var ua = navigator.userAgent, p = null, to = null;
  if (/Android/i.test(ua)) {{ p = 'Android'; to = '{android_to}'; }}
  else if (/iPhone|iPad|iPod/i.test(ua)) {{ {ios_to} }}
  if (!p) return;
  var b = document.getElementById('primary');
  b.href = to;
  b.querySelector('span').textContent = {json.dumps(t['btn_for'], ensure_ascii=False)}.replace('{{p}}', p);
}})();
</script>
</body>
</html>
'''


def privacy(lang, texts, css):
    t = texts[lang]['privacy']
    root = '' if lang == 'en' else '../'
    secs = ''.join(f'<h2>{h}</h2>' + ''.join(f'<p>{p}</p>' for p in ps) for h, ps in t['body'])
    return f'''<!doctype html>
<html lang="{HTML_LANG.get(lang, lang)}"{' dir="rtl"' if lang in RTL else ''}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{t['title']}</title>
{head_common(lang, 'privacy', css)}
<style>.doc{{max-width:720px;margin:0 auto;padding:40px 20px 80px}}.doc h1{{font-size:40px;letter-spacing:-.02em;margin:24px 0 4px;hyphens:auto;overflow-wrap:break-word}}.doc h2{{font-size:22px;margin:36px 0 8px}}.doc p{{margin:0 0 12px;color:var(--ink)}}.doc .meta{{color:var(--muted)}}.doc .bar{{display:flex;align-items:center;gap:12px}}.doc .home{{display:inline-flex;align-items:center;gap:8px;font-weight:700;text-decoration:none}}.doc .home img{{width:28px;height:28px;border-radius:8px}}</style>
</head>
<body>
<main class="doc">
<div class="bar"><a class="home" href="./"><img src="{root}icon-512.png" alt="" width="28" height="28">{t['back']}</a>{lang_menu(lang, 'privacy', texts[lang]['lang_label'])}</div>
<h1>{t['h1']}</h1>
<p class="meta">{t['updated'].replace('{DATE}', UPDATED)}</p>
{secs}
</main>
</body>
</html>
'''


def feedback(lang, texts, css):
    """Where people send feedback. The app links here and does nothing else (owner
    2026-10-21): the ways to reach us can change without an app release. Same look as
    the home page, but each thing is said once (owner 2026-10-28: the address showed
    four times, "turn it back on" twice): a short hero, the two ways, what to include,
    how to take a screenshot."""
    t = texts[lang]['feedback']
    h = texts[lang]['home']
    root = '' if lang == 'en' else '../'
    studio = 'https://cozypi.com/' + ('' if lang == 'en' else f'{lang}/')
    issue = f'{REPO}/issues/new'
    mail = 'support@cozypi.com'
    steps = ''.join(f'<li><span class="num">{n}</span><span>{x}</span></li>' for n, x in enumerate(t['shot_steps'], 1))
    tips = ''.join(f'<div class="feat"><div class="ic">{ic(k)}</div><p>{x}</p></div>'
                   for k, x in zip(('iphone', 'list', 'bug'), t['tips']))
    return f"""<!doctype html>
<html lang="{HTML_LANG.get(lang, lang)}"{' dir="rtl"' if lang in RTL else ''}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{t['title']}</title>
<meta name="description" content="{t['intro']}">
{head_common(lang, 'feedback', css)}
</head>
<body class="fb">
<header class="hero">
  {COLLAGE}
  <div class="veil"></div>
  <div class="wrap">
    <div class="top">
      <a class="brand" href="./"><img src="{root}icon-512.png" alt="" width="32" height="32">Cozy Safe</a>
      {lang_menu(lang, 'feedback', texts[lang]['lang_label'])}
    </div>
    <div class="hero-text">
      <h1>{t['h1']}</h1>
      <p class="lead">{t['intro']}</p>
    </div>
  </div>
</header>
<main class="wrap">
  <section class="block ways">
    <article class="way main">
      <div class="ic">{ic('mail', 26)}</div>
      <h2>{t['email_h']}</h2>
      <p>{t['email_p']}</p>
      <div class="addr"><code>{mail}</code>
        <button type="button" id="copy" data-done="{t['copied']}" aria-label="{t['copy']} {mail}">{ic('copy', 18)}<span>{t['copy']}</span></button></div>
      <a class="get" href="mailto:{mail}?subject=Cozy%20Safe">{ic('mail', 18)}{t['write']}</a>
    </article>
    <article class="way">
      <div class="ic">{ic('code', 26)}</div>
      <h2>{t['gh_h']}</h2>
      <p>{t['gh_p']}</p>
      <a class="get alt" href="{issue}" rel="noopener">{ic('bug', 18)}{t['gh_link']}</a>
    </article>
  </section>
  <section class="block">
    <h2>{t['tips_h']}</h2>
    <div class="features">{tips}</div>
    <p class="never">{t['never']}</p>
  </section>
  <section class="block">
    <h2>{t['shot_h']}</h2>
    <ol class="steps">{steps}</ol>
  </section>
</main>
<footer>
  <div class="wrap">
    <a class="brand" href="./"><img src="{root}icon-512.png" alt="" width="28" height="28">Cozy Safe</a>
    <span>{h['f_by']} <a href="{studio}">Cozy Pi</a></span>
    <a class="gh" href="{REPO}">{gh(15)}{h['f_src']}</a>
    <span>{h['f_lic']}</span>
    <a href="privacy">{h['f_priv']}</a>
  </div>
</footer>
<script>
(function () {{
  var b = document.getElementById('copy'), label = b.querySelector('span');
  b.addEventListener('click', function () {{
    var done = function () {{ var old = label.textContent; label.textContent = b.dataset.done; b.classList.add('ok');
      setTimeout(function () {{ label.textContent = old; b.classList.remove('ok'); }}, 1600); }};
    if (navigator.clipboard) navigator.clipboard.writeText('{mail}').then(done, function () {{}});
  }});
}})();
</script>
</body>
</html>
"""


def sitemap():
    urls = ''
    for pg in PAGES:
        alts = ''.join(f'<xhtml:link rel="alternate" hreflang="{HTML_LANG.get(c, c)}" href="{SITE}{path(c, pg)}"/>' for c in IDS)
        alts += f'<xhtml:link rel="alternate" hreflang="x-default" href="{SITE}{path("en", pg)}"/>'
        urls += ''.join(f'<url><loc>{SITE}{path(c, pg)}</loc>{alts}</url>\n' for c in IDS)
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
            f'xmlns:xhtml="http://www.w3.org/1999/xhtml">\n{urls}</urlset>\n')


if __name__ == '__main__':
    texts = load()
    pub = os.path.join(HERE, 'public')
    # Content hash in the CSS URL: cozypi.com makes browsers keep static files for hours.
    css = hashlib.sha256(open(os.path.join(pub, 'style.css'), 'rb').read()).hexdigest()[:8]
    for c in IDS:
        d = pub if c == 'en' else os.path.join(pub, c)
        os.makedirs(d, exist_ok=True)
        open(os.path.join(d, 'index.html'), 'w', encoding='utf-8').write(page(c, texts, css))
        open(os.path.join(d, 'privacy.html'), 'w', encoding='utf-8').write(privacy(c, texts, css))
        open(os.path.join(d, 'feedback.html'), 'w', encoding='utf-8').write(feedback(c, texts, css))
    open(os.path.join(pub, 'sitemap.xml'), 'w').write(sitemap())
    print(f'built {len(IDS)} languages x {len(PAGES)} pages + sitemap.xml')
