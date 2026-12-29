import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { lstatSync, readFileSync } from 'node:fs';
import { posix } from 'node:path';
import { fileURLToPath } from 'node:url';

// Accept invocation from either repository root or the native client.
process.chdir(fileURLToPath(new URL('../../', import.meta.url)));

const FORBIDDEN_PREFIXES = [
  'data/',
  'public/',
  'dist-ipad/',
  'runtime/',
  'local_private/',
  'sdks/',
  'ios9-native/.theos/',
  'ios9-native/packages/',
  'ios9-native/obj/',
  'ios9-native/.obj/'
];

const FORBIDDEN_EXTENSIONS = [
  '.epub',
  '.mobi',
  '.pdf',
  '.zip',
  '.7z',
  '.deb',
  '.ipa',
  '.dict',
  '.dict.dz',
  '.idx',
  '.idx.gz',
  '.mdx',
  '.mdd',
  '.sdk',
  '.app',
  '.dylib',
  '.o',
  '.framework'
];

const SQLITE_ALLOWLIST = new Set([
  'ios9-native/Resources/sample_content.sqlite'
]);

const IOS10_BLACKLIST = [
  'NSISO8601DateFormatter',
  'safeAreaLayoutGuide',
  'safeAreaInsets',
  'UIImpactFeedbackGenerator',
  'UIGraphicsImageRenderer',
  'UIWindowScene',
  'UIScene',
  'UIStatusBarManager',
  'UIHostingController',
  'UISheetPresentationController',
  'systemBackgroundColor',
  'labelColor',
  'systemImageNamed'
];

const PRIVACY_PATH_PATTERNS = [
  /\/Users\/[^\s"'`]+/,
  /\/home\/[^\s"'`]+/,
  /[A-Za-z]:\\Users\\[^\s"'`]+/
];

function listTrackedFiles() {
  const output = execFileSync('git', ['ls-files', '--stage', '-z'], { encoding: 'utf8' });
  return output.split('\0').filter(Boolean).map(entry => {
    const tab = entry.indexOf('\t');
    const [mode, , stage] = entry.slice(0, tab).split(' ');
    const raw = entry.slice(tab + 1);
    return { mode, stage, path: raw.replace(/\\/g, '/'), raw };
  });
}

function checkTrackedPrivacy(files, violations) {
  for (const { path: file } of files) {
    const lower = file.toLowerCase();
    for (const prefix of FORBIDDEN_PREFIXES) {
      if (lower === prefix.slice(0, -1) || lower.startsWith(prefix) ||
          (prefix.split('/').length === 2 && lower.includes('/' + prefix))) {
        violations.push(`Tracked path in forbidden directory (${prefix}): ${file}`);
      }
    }

    const base = posix.basename(lower);
    if (base === '.env' || base.startsWith('.env.')) {
      violations.push(`Tracked env file: ${file}`);
    }

    if (/\.(?:sdk|app|framework)\//.test(lower)) {
      violations.push(`Tracked SDK or generated bundle path: ${file}`);
    }

    if (/bootstrap[_-]?prompt/i.test(base)) {
      violations.push(`Tracked local bootstrap prompt file: ${file}`);
    }

    if (/\.azw[^/]*$/i.test(lower)) {
      violations.push(`Tracked forbidden eBook file: ${file}`);
    }

    for (const ext of FORBIDDEN_EXTENSIONS) {
      if (lower.endsWith(ext)) {
        violations.push(`Tracked forbidden binary/asset (${ext}): ${file}`);
      }
    }

    if (/\.sqlite[^/]*$/i.test(lower) && !SQLITE_ALLOWLIST.has(file)) {
      violations.push(`Tracked forbidden sqlite file: ${file}`);
    }
  }
}

const nativeRoot = 'ios9-native';
const nativeSources = [
  'AppDelegate.h', 'AppDelegate.m', 'WDBenchLogger.h', 'WDBenchLogger.m',
  'WDBookInbox.h', 'WDBookInbox.m', 'WDBookImporter.h', 'WDBookImporter.m', 'WDBookImportContent.h', 'WDBookImportContent.m',
  'WDBookMedia.h', 'WDBookMedia.m', 'WDBookshelfViewController.h', 'WDBookshelfViewController.m',
  'WDDictionaryUI.h', 'WDDictionaryUI.m', 'WDExchange.h', 'WDExchange.m', 'WDV3Exchange.h', 'WDV3Exchange.m',
  'WDGlossLayoutManager.h', 'WDGlossLayoutManager.m',
  'WDImagePreviewViewController.h', 'WDImagePreviewViewController.m',
  'WDOfflineSpeech.h', 'WDOfflineSpeech.m', 'WDReaderNavigator.h', 'WDReaderNavigator.m', 'WDReaderViewController.h', 'WDReaderViewController.m', 'WDStorage.h', 'WDStorage.m', 'WDLearningStore.h', 'WDLearningStore.m',
  'WDSettingsViewController.h', 'WDSettingsViewController.m', 'WDSettingsExchange.h', 'WDSettingsExchange.m',
  'WDStatsViewController.h', 'WDStatsViewController.m', 'WDTextLayout.h', 'WDTextLayout.m', 'WDVocabViewController.h', 'WDVocabViewController.m',
  'WDWiFiTransferInbox.h', 'WDWiFiTransferInbox.m', 'WDWiFiTransferServer.h', 'WDWiFiTransferServer.m',
  'WDZipArchive.h', 'WDZipArchive.m', 'main.m'
];
const samplePath = nativeRoot + '/Resources/sample_content.sqlite';
// Only the tracked, byte-exact artifact from prepare-native-db.mjs --sample is allowed.
const sampleSha256 = '23bab7d1c966e3eea0d1ff30258a518697dd7bd68a8418dcd1e9cb3cd1b35c09';
const upgradePreinst = nativeRoot + '/layout/DEBIAN/preinst';
const upgradePreinstSha256 = 'ec7862c050c4cb6029e83cd906b01e6607b4722dca04f88869c21d2faff1420a';
const requiredNative = [
  upgradePreinst,
  nativeRoot + '/Makefile', nativeRoot + '/control', nativeRoot + '/Resources/Info.plist',
  samplePath,
  nativeRoot + '/scripts/audit-ios9-deb.mjs', nativeRoot + '/scripts/smoke-guard.mjs',
  nativeRoot + '/tests/nativeSync.test.ts', nativeRoot + '/tests/v3-exchange.test.mjs', nativeRoot + '/tests/sentence-review.test.mjs', nativeRoot + '/tests/V3RoundtripHarness.m', nativeRoot + '/tests/learning-storage.test.mjs', nativeRoot + '/tests/reference/v2.ts',
  nativeRoot + '/tests/package.json', nativeRoot + '/tests/package-lock.json',
  nativeRoot + '/tests/README.md',
  ...nativeSources.map(name => nativeRoot + '/Sources/' + name)
];

function plainPath(path) {
  // lstat each expected component, never resolve an unexpected directory or link.
  const parts = path.split('/');
  for (let i = 1; i <= parts.length; i++) {
    const current = parts.slice(0, i).join('/');
    const stat = lstatSync(current, { throwIfNoEntry: false });
    if (!stat) throw new Error('Missing ' + current);
    if (i < parts.length) {
      if (!stat.isDirectory()) throw new Error('Expected an ordinary directory: ' + current);
    } else if (!stat.isFile() || stat.nlink !== 1) {
      throw new Error('Expected an ordinary unlinked file: ' + current);
    }
  }
}

function readText(file) {
  const source = new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(file));
  if (!source.trim() || source.includes('\0')) throw new Error('Expected UTF-8 text: ' + file);
  return source;
}

function expect(ok, failure) {
  if (!ok) throw new Error(failure);
}

// Recognize the same flat metadata as before, plus a strictly scoped
// document-type array. No general recursive XML or entity expansion.
function readPlist(file) {
  const xml = readText(file);
  expect(Buffer.byteLength(xml) <= 131072, 'Native Info.plist exceeds its metadata budget');
  const body = /^(?:\s*<\?xml version="1\.0" encoding="UTF-8"\?>)?(?:\s*<!DOCTYPE plist PUBLIC "-\/\/Apple\/\/DTD PLIST 1\.0\/\/EN" "http:\/\/www\.apple\.com\/DTDs\/PropertyList-1\.0\.dtd">)?\s*<plist version="1\.0">\s*<dict>([\s\S]*?)<\/dict>\s*<\/plist>\s*$/.exec(xml.replace(/<!--[\s\S]*?-->/g, ''));
  expect(body, 'Invalid native Info.plist envelope');
  const source = body[1];
  const fields = new Map();
  const key = /\s*<key>([\w~]+)<\/key>\s*/gy;
  const value = /(<string>[^<&]*<\/string>|<integer>\d+<\/integer>|<(?:true|false)\s*\/>|<array>(?:\s*(?:<integer>\d+<\/integer>|<string>[^<&]*<\/string>))*\s*<\/array>)/gy;
  const document = /<array>(?:\s*<dict>(?:\s*<key>\w+<\/key>\s*(?:<string>[\w.-]+<\/string>|<array>(?:\s*<string>[\w.-]+<\/string>)+\s*<\/array>))*\s*<\/dict>){3}\s*<\/array>/gy;
  let offset = 0;
  while (source.slice(offset).trim()) {
    key.lastIndex = offset;
    const field = key.exec(source);
    expect(field, 'Invalid native Info.plist key');
    const parser = field[1] === 'CFBundleDocumentTypes' ? document : value;
    parser.lastIndex = key.lastIndex;
    const token = parser.exec(source);
    expect(token && !fields.has(field[1]), 'Invalid or duplicate native Info.plist field: ' + field[1]);
    fields.set(field[1], token[0]);
    offset = parser.lastIndex;
  }
  return fields;
}

function verifyDocumentTypes(value) {
  const expected = new Map([
    ['EPUB', ['org.idpf.epub-container', 'epub']],
    ['HTML', ['public.html', 'html,htm']],
    ['Markdown', ['net.daringfireball.markdown', 'md']]
  ]);
  const fields = value?.matchAll(/<dict>([\s\S]*?)<\/dict>/g);
  expect(fields, 'Native Info.plist requires document types');
  for (const [, item] of fields) {
    const keys = new Map();
    for (const [, name, content] of item.matchAll(/<key>(\w+)<\/key>\s*(<string>[\w.-]+<\/string>|<array>(?:\s*<string>[\w.-]+<\/string>)+\s*<\/array>)/g)) {
      expect(!keys.has(name), 'Duplicate document type key: ' + name);
      const array = name === 'LSItemContentTypes' || name === 'CFBundleTypeExtensions';
      expect(content.startsWith(array ? '<array>' : '<string>'), 'Incorrect document association field type: ' + name);
      keys.set(name, [...content.matchAll(/<string>([\w.-]+)<\/string>/g)].map(match => match[1]).join(','));
    }
    const name = keys.get('CFBundleTypeName');
    const type = expected.get(name);
    expect(keys.size === 5 && type && keys.get('CFBundleTypeRole') === 'Viewer' &&
      keys.get('LSHandlerRank') === 'Alternate' && keys.get('LSItemContentTypes') === type[0] &&
      keys.get('CFBundleTypeExtensions') === type[1], 'Unexpected document association');
    expected.delete(name);
  }
  expect(expected.size === 0, 'Missing EPUB, HTML or Markdown document association');
}

function readControl(file) {
  const fields = new Map();
  let field = '';
  for (const line of readText(file).trimEnd().split(/\r?\n/)) {
    if (/^[ \t]/.test(line) && field) {
      fields.set(field, fields.get(field) + '\n' + line.trim());
      continue;
    }
    const match = /^([A-Za-z][A-Za-z0-9-]*):[ \t]*(.*)$/.exec(line);
    expect(match, 'Invalid native Debian control field');
    field = match[1].toLowerCase();
    expect(!fields.has(field), 'Duplicate native Debian control field: ' + field);
    fields.set(field, match[2].trim());
  }
  return fields;
}

function verifyNativeMetadata() {
  const control = readControl(nativeRoot + '/control');
  const plist = readPlist(nativeRoot + '/Resources/Info.plist');
  verifyDocumentTypes(plist.get('CFBundleDocumentTypes'));
  expect(control.get('architecture') === 'iphoneos-arm', 'Native control must declare Architecture: iphoneos-arm');
  expect(control.get('package') === 'com.fuchenw.worddrizzle', 'Unexpected native package identity');
  expect(plist.get('MinimumOSVersion') === '<string>9.0</string>', 'Native deployment floor must be iOS 9.0');
  expect(plist.get('CFBundleIdentifier') === '<string>com.fuchenw.worddrizzle</string>' &&
    plist.get('CFBundleExecutable') === '<string>WordDrizzle</string>' &&
    plist.get('CFBundlePackageType') === '<string>APPL</string>', 'Unexpected native app identity');
  expect(control.get('version') === '0.9.0' && plist.get('CFBundleVersion') === '<string>11</string>' &&
    plist.get('CFBundleShortVersionString') === '<string>' + control.get('version') + '</string>',
    'Native bundle and Debian versions must match');
  expect(plist.get('UIDeviceFamily')?.replace(/\s/g, '') === '<array><integer>2</integer></array>',
    'Native app must target the iPad device family');
  for (const key of ['LSRequiresIPhoneOS', 'UIRequiresFullScreen']) {
    expect(/^<true\s*\/>$/.test(plist.get(key)), 'Native Info.plist must enable ' + key);
  }
  for (const key of plist.keys()) {
    expect(!/^NS.*UsageDescription$/.test(key) && key !== 'UIBackgroundModes' && key !== 'NSAppTransportSecurity',
      'Unexpected permission or network setting in offline Info.plist: ' + key);
  }
  for (const key of ['UIFileSharingEnabled', 'LSSupportsOpeningDocumentsInPlace']) {
    expect(!plist.has(key) || /^<false\s*\/>$/.test(plist.get(key)), 'Unexpected document sharing: ' + key);
  }
  const makefile = readText(nativeRoot + '/Makefile').replace(/\\\r?\n/g, ' ');
  function value(key) {
    const fields = [...makefile.matchAll(new RegExp('^' + key + '[ \\t]*(?::|\\?)?=[ \\t]*([^#\\r\\n]*)', 'gm'))];
    expect(fields.length === 1, 'Native Makefile must declare ' + key + ' once');
    return fields[0][1].trim();
  }
  expect(value('ARCHS') === 'arm64' && /^iphone:clang:[\w.]+:9\.0$/.test(value('TARGET')),
    'Native Makefile must target ARM64 / iOS 9.0');
  expect(value('APPLICATION_NAME') === 'WordDrizzle' && value('WordDrizzle_INSTALL_PATH') === '/Applications',
    'Native Makefile must install WordDrizzle.app under /Applications');
  expect(value('WordDrizzle_RESOURCE_DIRS') === 'Resources', 'Native Makefile must bundle Resources');
  expect(value('WordDrizzle_CFLAGS') === '-fobjc-arc', 'Native Makefile must enable ARC');
  expect(value('WordDrizzle_LIBRARIES').split(/\s+/).sort().join(' ') === 'sqlite3 z',
    'Native Makefile must link only system libsqlite3 and libz');
  expect(value('WordDrizzle_FRAMEWORKS').split(/\s+/).sort().join(' ') === 'AVFoundation CoreGraphics Foundation ImageIO QuartzCore UIKit',
    'Native Makefile must link only the expected system frameworks');
  const units = value('WordDrizzle_FILES').split(/\s+/).sort();
  const required = nativeSources.filter(name => name.endsWith('.m')).map(name => 'Sources/' + name).sort();
  expect(units.join(' ') === required.join(' '), 'Native Makefile must build all expected Objective-C units');
}

function scanSource(path, violations) {
  // Remove comments, preserving line numbers. Keep strings to catch late selector lookup.
  const code = readText(path).replace(/"(?:[^"\\]|\\[\s\S])*"|'(?:[^'\\]|\\[\s\S])*'|\/\*[\s\S]*?\*\/|\/\/[^\r\n]*/g,
    token => token.startsWith('/') ? token.replace(/[^\r\n]/g, ' ') : token);
  for (const [idx, line] of code.split(/\r?\n/).entries()) {
    for (const api of IOS10_BLACKLIST) {
      if (new RegExp('\\b' + api + '\\b').test(line)) {
        violations.push(`Unsupported post-iOS 9 API "${api}" in ${path}:${idx + 1}`);
      }
    }
    if (PRIVACY_PATH_PATTERNS.some(pattern => pattern.test(line))) {
      violations.push(`Hardcoded local user path in ${path}:${idx + 1}`);
    }
  }
}

async function verifySample() {
  expect(Number(process.versions.node.split('.')[0]) >= 24, 'Native sample audit requires Node 24+ with node:sqlite');
  let DatabaseSync;
  try { ({ DatabaseSync } = await import('node:sqlite')); }
  catch { throw new Error('Native sample audit requires Node 24+ with node:sqlite enabled'); }
  for (const suffix of ['-wal', '-shm', '-journal']) {
    expect(!lstatSync(samplePath + suffix, { throwIfNoEntry: false }), 'Native sample database must not have sidecars');
  }
  expect(lstatSync(samplePath).size <= 128 * 1024, 'Native sample database is oversized');
  const bytes = readFileSync(samplePath);
  expect(createHash('sha256').update(bytes).digest('hex') === sampleSha256,
    'Native sample database differs from the canonical synthetic v1 fixture');
  const db = new DatabaseSync(samplePath, { readOnly: true });
  try {
    expect(db.prepare('PRAGMA application_id').get().application_id === 0x57444354 &&
      db.prepare('PRAGMA user_version').get().user_version === 1, 'Native sample database must be WDCT v1');
    expect(db.prepare('PRAGMA quick_check').get().quick_check === 'ok', 'Native sample failed SQLite quick_check');
    const tables = db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name").all();
    expect(tables.map(row => row.name).join(',') === 'chapters,dictionary,meta,paragraphs',
      'Native sample database must contain content tables only');
    expect(db.prepare("SELECT value FROM meta WHERE key = 'schema_version'").get()?.value === '1',
      'Native sample metadata must declare schema version 1');
    for (const [table, expected] of [['chapters', 2], ['paragraphs', 4], ['dictionary', 3]]) {
      expect(db.prepare('SELECT count(*) AS count FROM ' + table).get().count === expected,
        'Native sample database has unexpected synthetic row counts');
    }
  } finally {
    db.close();
  }
}

async function checkIos9Native(tracked, violations) {
  const entries = tracked.filter(entry => {
    const path = entry.path.toLowerCase();
    return path === nativeRoot || path.startsWith(nativeRoot + '/');
  });
  if (!entries.length && !lstatSync(nativeRoot, { throwIfNoEntry: false })) {
    return { checked: false, sourceCount: 0 };
  }
  const available = new Set();
  for (const entry of entries) {
    if (entry.raw !== entry.path || entry.mode !== (entry.path === upgradePreinst ? '100755' : '100644') || entry.stage !== '0' || !requiredNative.includes(entry.path)) {
      violations.push('Unexpected tracked native file or mode: ' + entry.path);
    } else {
      available.add(entry.path);
    }
  }
  for (const path of requiredNative) {
    if (!available.has(path)) violations.push('Missing tracked native file: ' + path);
  }
  if (!violations.length) {
    try {
      for (const path of requiredNative) plainPath(path);
      verifyNativeMetadata();
      expect(createHash('sha256').update(readFileSync(upgradePreinst)).digest('hex') === upgradePreinstSha256,
        'Unexpected WordDrizzle preinst content');
      for (const name of nativeSources) scanSource(nativeRoot + '/Sources/' + name, violations);
      if (!violations.length) await verifySample();
    } catch (error) {
      violations.push(error.message);
    }
  }
  return { checked: true, sourceCount: nativeSources.length };
}

const trackedFiles = listTrackedFiles();
const violations = [];
checkTrackedPrivacy(trackedFiles, violations);
const ios9Result = await checkIos9Native(trackedFiles, violations);

if (violations.length > 0) {
  console.error('smoke-guard failed with violations:');
  for (const item of violations) {
    console.error('  -', item);
  }
  process.exit(1);
}

console.log(
  `smoke-guard OK · tracked=${trackedFiles.length} · ios9_native=${ios9Result.checked ? `checked(${ios9Result.sourceCount} files)` : 'not_present_yet'}`
);
