import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  closeSync, constants, fstatSync, lstatSync, mkdirSync, mkdtempSync, openSync, readdirSync, readSync, rmSync, writeFileSync
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { DatabaseSync } from 'node:sqlite';

const root = fileURLToPath(new URL('../../', import.meta.url));
const appID = 'com.fuchenw.worddrizzle';
const executable = 'WordDrizzle';
const prefix = 'Applications/WordDrizzle.app';
const sampleName = 'sample_content.sqlite';
const version = '0.9.0';
const buildVersion = '11';
const preinstSha256 = 'ec7862c050c4cb6029e83cd906b01e6607b4722dca04f88869c21d2faff1420a';
const maxArchive = 32 * 1024 * 1024;
const maxPlist = 128 * 1024;
const decoder = new TextDecoder('utf-8', { fatal: true });
const forbidden = new Set([
  'safeAreaLayoutGuide', 'safeAreaInsets', 'safeAreaInsetsDidChange',
  'UIImpactFeedbackGenerator', 'UINotificationFeedbackGenerator', 'UISelectionFeedbackGenerator',
  'UIFeedbackGenerator', 'UIGraphicsImageRenderer', 'UIGraphicsImageRendererFormat',
  'UIFontMetrics', 'UIContextMenuInteraction', 'UIScene', 'UIWindowScene', 'NSISO8601DateFormatter',
  'systemBackgroundColor', 'labelColor', 'registerForTraitChanges:'
]);

function check(condition, message) {
  if (!condition) throw new Error(message);
}

function limitedFile(path, max) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = fstatSync(fd);
    check(info.isFile() && info.size > 0 && info.size <= max, 'Input is not a bounded regular file');
    const result = Buffer.alloc(info.size);
    let offset = 0;
    while (offset < result.length) {
      const n = readSync(fd, result, offset, result.length - offset, offset);
      check(n > 0, 'Input changed while being read');
      offset += n;
    }
    check(readSync(fd, Buffer.alloc(1), 0, 1, offset) === 0, 'Input changed while being read');
    return result;
  } finally { closeSync(fd); }
}

// Independent of the Git index: this audit must also work on a sparse source export.
const nativeModules = [
  'AppDelegate', 'WDBenchLogger', 'WDBookInbox', 'WDBookImporter', 'WDBookImportContent', 'WDBookMedia', 'WDBookshelfViewController', 'WDDictionaryUI', 'WDExchange', 'WDV3Exchange',
  'WDGlossLayoutManager', 'WDImagePreviewViewController', 'WDOfflineSpeech', 'WDReaderNavigator', 'WDReaderViewController', 'WDSettingsViewController', 'WDSettingsExchange', 'WDStatsViewController', 'WDStorage', 'WDLearningStore', 'WDTextLayout', 'WDVocabViewController', 'WDWiFiTransferInbox', 'WDWiFiTransferServer', 'WDZipArchive'
];

function verifyNativeSources() {
  const directory = join(root, 'ios9-native');
  const sources = join(directory, 'Sources');
  check(lstatSync(sources).isDirectory(), 'Expected a native source directory');
  const names = ['main.m', ...nativeModules.flatMap(name => [name + '.h', name + '.m'])];
  const entries = readdirSync(sources, { withFileTypes: true });
  check(entries.length === names.length && entries.every(entry => entry.isFile() && names.includes(entry.name)),
    'Unexpected or missing native source, header or file type');
  for (const name of names) {
    const source = decoder.decode(limitedFile(join(sources, name), 512 * 1024));
    check(source.trim() && !source.includes('\0'), 'Expected nonempty UTF-8 source: ' + name);
  }
  const makefile = decoder.decode(limitedFile(join(directory, 'Makefile'), 64 * 1024));
  const lines = makefile.replace(/\\\r?\n/g, ' ');
  const lists = [...lines.matchAll(/^[ \t]*WordDrizzle_FILES[ \t]*([:+?]?=)[ \t]*([^#\r\n]*)/gm)];
  check(lists.length === 1 && lists[0][1] === '=', 'Expected a single native Makefile source list');
  const units = lists[0][2].trim().split(/\s+/).sort();
  const required = names.filter(name => name.endsWith('.m')).map(name => 'Sources/' + name).sort();
  check(units.join(' ') === required.join(' '), 'Build every native implementation exactly once');
  const libraries = [...lines.matchAll(/^[ \t]*WordDrizzle_LIBRARIES[ \t]*=[ \t]*([^#\r\n]*)/gm)];
  check(libraries.length === 1 && libraries[0][1].trim().split(/\s+/).sort().join(' ') === 'sqlite3 z',
    'Only libsqlite3 and libz are permitted here');
  const frameworks = [...lines.matchAll(/^[ \t]*WordDrizzle_FRAMEWORKS[ \t]*=[ \t]*([^#\r\n]*)/gm)];
  check(frameworks.length === 1 && frameworks[0][1].trim().split(/\s+/).sort().join(' ') ===
    'AVFoundation CoreGraphics Foundation ImageIO QuartzCore UIKit', 'Unexpected native framework list');


}

function run(command, args, maxBuffer, input) {
  const result = spawnSync(command, args, { input, maxBuffer, timeout: 15000, windowsHide: true });
  check(!result.error && result.status === 0, command + ' failed, timed out, or exceeded its output limit');
  return result.stdout;
}

function within(bytes, offset, length) {
  return Number.isSafeInteger(offset) && Number.isSafeInteger(length) &&
    offset >= 0 && length >= 0 && offset <= bytes.length && length <= bytes.length - offset;
}

function arArchive(bytes) {
  check(bytes.toString('ascii', 0, 8) === '!<arch>\n', 'Invalid Debian ar header');
  let offset = 8;
  const members = [];
  while (offset < bytes.length) {
    check(members.length < 3 && within(bytes, offset, 60), 'Unexpected Debian ar members');
    const name = bytes.toString('latin1', offset, offset + 16).trimEnd().replace(/\/$/, '');
    const sizeText = bytes.toString('latin1', offset + 48, offset + 58).trim();
    check(/^\d+$/.test(sizeText) && bytes.toString('ascii', offset + 58, offset + 60) === '\x60\n',
      'Invalid Debian member header');
    const size = Number(sizeText);
    const start = offset + 60;
    check(size > 0 && within(bytes, start, size + (size % 2)), 'Truncated Debian member');
    if (size % 2) check(bytes[start + size] === 10, 'Invalid Debian member padding');
    members.push({ name, start, size });
    offset = start + size + (size % 2);
  }
  check(members.length === 3 && members[0].name === 'debian-binary' && members[0].size === 4 &&
    bytes.toString('ascii', members[0].start, members[0].start + 4) === '2.0\n' &&
    members[1].name === 'control.tar.gz' && members[2].name === 'data.tar.gz',
    'Legacy iOS 9 packages require gzip control and data members');
}

function tarText(header, start, size) {
  const field = header.subarray(start, start + size);
  const nul = field.indexOf(0);
  if (nul < 0) return decoder.decode(field);
  check(field.subarray(nul).every(byte => byte === 0), 'Unexpected tar name padding');
  return decoder.decode(field.subarray(0, nul));
}

function tarNumber(header, start, size) {
  const field = header.toString('latin1', start, start + size).replace(/^[ \0]+|[ \0]+$/g, '');
  check(/^[0-7]+$/.test(field), 'Invalid tar numeric field');
  return Number.parseInt(field, 8);
}

// Do not extract a tar path to disk. Reject all links and extension records, even when not used.
function tarEntries(bytes, allowedFiles, allowedDirs) {
  let offset = 0;
  const files = new Map(), names = new Set();
  while (within(bytes, offset, 512)) {
    const header = bytes.subarray(offset, offset + 512);
    if (header.every(byte => byte === 0)) {
      check(within(bytes, offset, 1024) && bytes.subarray(offset).every(byte => byte === 0), 'Invalid tar end padding');
      return files;
    }
    const magic = header.toString('latin1', 257, 263);
    check(magic === 'ustar\0' || magic === 'ustar ', 'Expected a bounded ustar/GNU header');
    let sum = 0;
    for (let i = 0; i < 512; i++) sum += i >= 148 && i < 156 ? 32 : header[i];
    check(sum === tarNumber(header, 148, 8), 'Invalid tar header checksum');
    const type = header[156];
    const isDir = type === 53;
    check(type === 0 || type === 48 || isDir, 'Links and special tar records are not allowed');
    const extra = magic === 'ustar\0' ? tarText(header, 345, 155) : '';
    let name = (extra ? extra + '/' : '') + tarText(header, 0, 100);
    if (name.startsWith('./')) name = name.slice(2);
    if (isDir && name.endsWith('/')) name = name.slice(0, -1);
    if (isDir && name === '.') name = '';
    check(name === '' && isDir || /^[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_.-]+)*$/.test(name) &&
      !name.split('/').some(part => part === '.' || part === '..'), 'Unsafe tar member path');
    check(!names.has(name), 'Duplicate tar member');
    names.add(name);
    check(isDir ? allowedDirs.has(name) : allowedFiles.has(name), 'Unexpected tar member');
    const size = tarNumber(header, 124, 12);
    const mode = tarNumber(header, 100, 8);
    const start = offset + 512;
    const padded = Math.ceil(size / 512) * 512;
    check(within(bytes, start, padded) && !(mode & 0o7022) && (!isDir || size === 0), 'Unsafe tar mode or size');
    check(bytes.subarray(start + size, start + padded).every(byte => byte === 0), 'Invalid tar file padding');
    if (!isDir) files.set(name, { bytes: bytes.subarray(start, start + size), mode });
    offset = start + padded;
  }
  throw new Error('Missing tar end marker');
}

function debControl(bytes) {
  check(bytes.length > 0 && bytes.length <= 16384, 'Invalid Debian control size');
  const fields = new Map();
  let current;
  // Windows checkouts can use CRLF. Do not silently strip embedded or stray CR.
  const control = decoder.decode(bytes);
  check(!/\r(?!\n)|\0/.test(control), 'Invalid Debian control character');
  for (const line of control.trimEnd().split(/\r?\n/)) {
    if (/^[ \t]/.test(line)) {
      check(current !== undefined && current !== 'package' && current !== 'architecture' &&
        current !== 'version' && current !== 'depends', 'Invalid Debian control continuation');
      continue;
    }
    const match = /^([A-Za-z0-9-]+):[ \t]*(.*)$/.exec(line);
    check(match, 'Invalid Debian control field');
    current = match[1].toLowerCase();
    check(!fields.has(current), 'Duplicate Debian control field');
    fields.set(current, match[2].trim());
  }
  check(fields.get('package') === appID && fields.get('architecture') === 'iphoneos-arm' &&
    fields.get('version') === version && /^firmware[ \t]*\(>=\s*9\.0\)$/.test(fields.get('depends') || ''),
  'Incorrect Debian package, architecture, release version or firmware dependency');
  for (const key of ['pre-depends', 'recommends', 'breaks', 'conflicts', 'replaces', 'provides', 'essential', 'protected']) {
    check(!fields.has(key), 'Unexpected Debian relationship or privilege field');
  }
}

const plistScript = [
  'import json, plistlib, sys',
  'class Unique(dict):',
  ' def __setitem__(self, key, value):',
  '  if key in self: raise ValueError("duplicate plist field")',
  '  super().__setitem__(key, value)',
  'raw = sys.stdin.buffer.read(131073)',
  'if len(raw) > 131072: raise ValueError("oversize")',
  'obj = plistlib.loads(raw, dict_type=Unique)',
  'if not isinstance(obj, dict): raise ValueError("expected plist dictionary")',
  'print(json.dumps(obj, allow_nan=False, ensure_ascii=True, separators=(",", ":")))'
].join('\n');

function plist(bytes) {
  check(bytes.length > 0 && bytes.length <= maxPlist, 'Invalid plist size');
  return JSON.parse(run(process.env.PYTHON || 'python3', ['-I', '-c', plistScript], 256 * 1024, bytes).toString('utf8'));
}

function appPlist(bytes) {
  const info = plist(bytes);
  check(info.CFBundleIdentifier === appID && info.CFBundleExecutable === executable &&
    info.MinimumOSVersion === '9.0' && info.CFBundlePackageType === 'APPL' &&
    info.CFBundleShortVersionString === version && info.CFBundleVersion === buildVersion && Array.isArray(info.UIDeviceFamily) &&
    info.UIDeviceFamily.length === 1 && info.UIDeviceFamily[0] === 2 && info.LSRequiresIPhoneOS === true &&
    info.UIRequiresFullScreen === true,
  'Incorrect app identity, device family or minimum version in Info.plist');
  check(!Object.keys(info).some(key => /^NS.*UsageDescription$/.test(key)) &&
    !Object.hasOwn(info, 'UIBackgroundModes') && !Object.hasOwn(info, 'NSAppTransportSecurity') &&
    !info.UIFileSharingEnabled && !info.LSSupportsOpeningDocumentsInPlace,
  'Unexpected privacy, background, network or document-sharing settings in offline Info.plist');
  const documentTypes = [
    ['EPUB', 'org.idpf.epub-container', ['epub']],
    ['HTML', 'public.html', ['html', 'htm']],
    ['Markdown', 'net.daringfireball.markdown', ['md']]
  ];
  const docs = info.CFBundleDocumentTypes;
  check(Array.isArray(docs) && docs.length === documentTypes.length &&
    documentTypes.every(([name, type, extensions]) => docs.filter(entry =>
      entry && typeof entry === 'object' && Object.keys(entry).length === 5 &&
      entry.CFBundleTypeName === name && entry.CFBundleTypeRole === 'Viewer' &&
      entry.LSHandlerRank === 'Alternate' &&
      JSON.stringify(entry.LSItemContentTypes) === JSON.stringify([type]) &&
      JSON.stringify(entry.CFBundleTypeExtensions) === JSON.stringify(extensions)
    ).length === 1), 'Unexpected or missing native document associations');

}

function appEntitlements(bytes) {
  check(Object.keys(plist(bytes)).length === 0, 'Unexpected entitlement: this offline sample requires none');
}

function noBlacklistedName(name) {
  const normalized = name.replace(/^_(?:OBJC_(?:CLASS|METACLASS)_\$_)?/, '');
  check(!forbidden.has(normalized), 'Known post-iOS-9 symbol or selector');
}

function cString(bytes, start, end) {
  const nul = bytes.indexOf(0, start);
  check(start < end && nul >= start && nul < end, 'Unterminated Mach-O string');
  return decoder.decode(bytes.subarray(start, nul));
}

function legacySignature(binary, sigStart, sigSize) {
  const bytes = binary.subarray(sigStart, sigStart + sigSize);
  check(bytes.length >= 12 && bytes.readUInt32BE(0) === 0xfade0cc0, 'Malformed code signature superblob');
  const end = bytes.readUInt32BE(4), count = bytes.readUInt32BE(8);
  check(count >= 2 && count <= 24 && end <= bytes.length && 12 + count * 8 <= end &&
    bytes.subarray(end).every(byte => byte === 0), 'Invalid code signature index');
  const blobs = new Map(), ranges = [];
  for (let i = 0; i < count; i++) {
    const slot = bytes.readUInt32BE(12 + i * 8), start = bytes.readUInt32BE(16 + i * 8);
    check((slot === 0 || slot === 2 || slot === 5 || slot === 7 || slot >= 0x1000 && slot <= 0x1005) &&
      !blobs.has(slot) && start >= 12 + count * 8 && start <= end - 8, 'Invalid code signature entry');
    const size = bytes.readUInt32BE(start + 4);
    check(size >= 8 && size <= end - start && !ranges.some(([a, b]) => start < b && start + size > a),
      'Overlapping or truncated code signature entry');
    blobs.set(slot, bytes.subarray(start, start + size));
    ranges.push([start, start + size]);
  }
  const directory = blobs.get(0), ent = blobs.get(5), der = blobs.get(7);
  check(directory && directory.length >= 44 && directory.readUInt32BE(0) === 0xfade0c02 &&
    ent && ent.readUInt32BE(0) === 0xfade7171,
  'Missing code directory/XML entitlement blob or unexpected CMS signer');
  appEntitlements(ent.subarray(8));
  if (der) {
    check(der.readUInt32BE(0) === 0xfade7172 && der.subarray(8).equals(Buffer.from([0x31, 0x00])),
      'Unexpected DER entitlements');
  }
  let legacySHA1 = false;
  for (const [slot, cd] of blobs) {
    if (slot !== 0 && (slot < 0x1000 || slot > 0x1005)) continue;
    check(cd.length >= 44 && cd.readUInt32BE(0) === 0xfade0c02 && (cd.readUInt32BE(12) & 2) !== 0,
      'Expected an ad-hoc CodeDirectory');
    const hashes = cd.readUInt32BE(16), ident = cd.readUInt32BE(20);
    const special = cd.readUInt32BE(24), pages = cd.readUInt32BE(28), limit = cd.readUInt32BE(32);
    const hashSize = cd[36], hashType = cd[37], pageLog = cd[39];
    const algorithm = hashType === 1 && hashSize === 20 ? 'sha1' : hashType === 2 && hashSize === 32 ? 'sha256' : '';
    const pageSize = 2 ** pageLog;
    check(algorithm && pageLog >= 12 && pageLog <= 16 && limit === sigStart && pages === Math.ceil(limit / pageSize) &&
      within(cd, hashes, pages * hashSize) && special >= 5 && hashes >= 44 + special * hashSize &&
      ident >= 44 && ident < hashes - special * hashSize,
    'Invalid code signature page or special hash table');
    check(cString(cd, ident, hashes - special * hashSize).length > 0, 'Missing code signature identifier');
    for (let i = 0; i < pages; i++) {
      const expected = createHash(algorithm).update(binary.subarray(i * pageSize, Math.min(limit, (i + 1) * pageSize))).digest();
      check(expected.equals(cd.subarray(hashes + i * hashSize, hashes + (i + 1) * hashSize)), 'Code-page hash mismatch');
    }
    check(createHash(algorithm).update(ent).digest().equals(cd.subarray(hashes - 5 * hashSize, hashes - 4 * hashSize)),
      'XML entitlements are not sealed by the code directory');
    if (der) {
      check(special >= 7 && createHash(algorithm).update(der).digest()
        .equals(cd.subarray(hashes - 7 * hashSize, hashes - 6 * hashSize)),
      'DER entitlements are not sealed by the code directory');
    }
    legacySHA1 ||= algorithm === 'sha1';
  }
  check(legacySHA1, 'Missing legacy SHA-1 CodeDirectory for iOS 9');
}

function macho(bytes) {
  check(bytes.length >= 32 && bytes.readUInt32LE(0) === 0xfeedfacf && bytes.readUInt32LE(4) === 0x0100000c &&
    (bytes.readUInt32LE(8) & 0x00ffffff) <= 1 && bytes.readUInt32LE(12) === 2,
  'Expected one thin arm64 (not arm64e) MH_EXECUTE');
  const commands = bytes.readUInt32LE(16), end = 32 + bytes.readUInt32LE(20);
  check(commands > 0 && commands <= 4096 && end <= bytes.length && commands * 8 <= end - 32,
    'Invalid Mach-O load-command table');
  let cursor = 32, min = 0, zlib = 0, imageIO = 0, speech = 0, quartzCore = 0, symtab, signature, entry;
  const strings = [], code = [];
  for (let i = 0; i < commands; i++) {
    check(cursor <= end - 8, 'Truncated Mach-O command');
    const type = bytes.readUInt32LE(cursor), size = bytes.readUInt32LE(cursor + 4);
    check(size >= 8 && size % 8 === 0 && size <= end - cursor, 'Invalid Mach-O command size');
    const data = bytes.subarray(cursor, cursor + size);
    if (type === 0x25) { // LC_VERSION_MIN_IPHONEOS
      check(size === 16 && data.readUInt32LE(8) === 0x00090000, 'Expected LC_VERSION_MIN_IPHONEOS 9.0.0');
      min++;
    } else if ([0x24, 0x2f, 0x30, 0x32, 0x80000033, 0x80000034].includes(type)) {
      throw new Error('Unexpected platform/version or modern dyld load command');
    } else if (type === 0xc) { // LC_LOAD_DYLIB
      check(size >= 24, 'Invalid dylib command');
      const pathOffset = data.readUInt32LE(8);
      check(pathOffset >= 24 && pathOffset < size, 'Invalid dylib path offset');
      const path = cString(data, pathOffset, size);
      if (path === '/usr/lib/libz.1.dylib') zlib++;
      if (path === '/System/Library/Frameworks/ImageIO.framework/ImageIO') imageIO++;
      if (path === '/System/Library/Frameworks/AVFoundation.framework/AVFoundation') speech++;
      if (path === '/System/Library/Frameworks/QuartzCore.framework/QuartzCore') quartzCore++;
    } else if (type === 0x2) { // LC_SYMTAB
      check(!symtab && size === 24, 'Invalid Mach-O symbol-table command');
      symtab = [8, 12, 16, 20].map(offset => data.readUInt32LE(offset));
    } else if (type === 0x1d) { // LC_CODE_SIGNATURE
      check(!signature && size === 16, 'Invalid Mach-O signature command');
      signature = [data.readUInt32LE(8), data.readUInt32LE(12)];
    } else if (type === 0x80000028) { // LC_MAIN
      check(entry === undefined && size === 24, 'Invalid Mach-O entrypoint command');
      entry = Number(data.readBigUInt64LE(8));
    } else if (type === 0x19) { // LC_SEGMENT_64
      check(size >= 72, 'Truncated Mach-O segment');
      const sections = data.readUInt32LE(64);
      const segFile = Number(data.readBigUInt64LE(40)), segSize = Number(data.readBigUInt64LE(48));
      check(size === 72 + sections * 80 && within(bytes, segFile, segSize), 'Invalid Mach-O segment range');
      for (let at = 72; at < size; at += 80) {
        const section = data.toString('latin1', at, at + 16).split('\0')[0];
        if (!['__text', '__objc_methname', '__objc_classname', '__cstring'].includes(section)) continue;
        const start = data.readUInt32LE(at + 48), length = Number(data.readBigUInt64LE(at + 40));
        check(within(bytes, start, length) && start >= end && start >= segFile &&
          start - segFile + length <= segSize, 'Invalid Mach-O section range');
        if (section === '__text') {
          check((data.readUInt32LE(60) & 4) !== 0, 'Mach-O text is not executable');
          code.push([start, start + length]);
        } else {
          strings.push({ section, start, end: start + length });
        }
      }
    }
    cursor += size;
  }
  check(cursor === end && min === 1 && zlib === 1 && imageIO === 1 && speech === 1 && quartzCore === 1 && symtab && signature &&
    code.some(([a, b]) => entry >= a && entry < b) && strings.some(row => row.section === '__objc_methname' && row.end > row.start),
  'Missing iOS version, entrypoint, symbols, ObjC selectors or signature');
  const [sigStart, sigSize] = signature;
  check(sigStart >= end && sigSize > 0 && within(bytes, sigStart, sigSize) && sigStart + sigSize === bytes.length &&
    code.every(([, b]) => b <= sigStart) && strings.every(row => row.end <= sigStart), 'Invalid signature or code extent');
  const [symbolStart, count, stringStart, stringSize] = symtab;
  const signedBytes = bytes.subarray(0, sigStart);
  check(symbolStart >= end && stringStart >= symbolStart + count * 16 && count > 0 && stringSize > 0 &&
    within(signedBytes, symbolStart, count * 16) && within(signedBytes, stringStart, stringSize),
  'Invalid Mach-O symbol/string-table bounds');
  let imported = 0;
  for (let i = 0; i < count; i++) {
    const at = symbolStart + i * 16;
    const flags = bytes[at + 4];
    if ((flags & 0xef) !== 1) continue; // N_UNDF | N_EXT, excluding STAB; allow N_PEXT bit.
    const offset = bytes.readUInt32LE(at);
    check(offset > 0 && offset < stringSize, 'Invalid undefined external string index');
    noBlacklistedName(cString(bytes, stringStart + offset, stringStart + stringSize));
    imported++;
  }
  check(imported > 0, 'Expected undefined external imports');
  for (const area of strings) {
    for (let at = area.start; at < area.end;) {
      const next = bytes.indexOf(0, at);
      check(next >= at && next < area.end, 'Unterminated selector or literal section');
      // Compare exact byte names; arbitrary literal bytes need not be valid UTF-8.
      noBlacklistedName(bytes.toString('latin1', at, next));
      at = next + 1;
    }
  }
  legacySignature(bytes, sigStart, sigSize);
  return imported;
}

function sha(bytes) { return createHash('sha256').update(bytes).digest('hex'); }

function knownSample() {
  const path = join(root, 'ios9-native', 'Resources', sampleName);
  const bytes = limitedFile(path, 256 * 1024);
  check(sha(bytes) === '23bab7d1c966e3eea0d1ff30258a518697dd7bd68a8418dcd1e9cb3cd1b35c09',
    'Expected the reviewed synthetic sample DB, not user state or a custom book');
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    check(db.prepare('PRAGMA quick_check').get().quick_check === 'ok' &&
      db.prepare('PRAGMA application_id').get().application_id === 0x57444354 &&
      db.prepare('PRAGMA user_version').get().user_version === 1 &&
      db.prepare('SELECT count(*) AS n FROM chapters').get().n === 2 &&
      db.prepare('SELECT count(*) AS n FROM paragraphs').get().n === 4 &&
      db.prepare('SELECT count(*) AS n FROM dictionary').get().n === 3, 'Invalid synthetic sample DB');
  } finally { db.close(); }
  return bytes;
}

function verifyMd5(file, dataFiles) {
  if (!file) return;
  check(file.bytes.length <= 4096, 'Oversized md5sums metadata');
  const rows = new Set();
  for (const line of decoder.decode(file.bytes).trimEnd().split('\n')) {
    const match = /^([0-9a-f]{32})  ((?:\.\/)?[A-Za-z0-9_.\/-]+)$/.exec(line);
    check(match, 'Invalid md5sums metadata');
    const name = match[2].replace(/^\.\//, '');
    check(!rows.has(name) && dataFiles.has(name) &&
      createHash('md5').update(dataFiles.get(name).bytes).digest('hex') === match[1], 'Incorrect md5sums metadata');
    rows.add(name);
  }
  check(rows.size === dataFiles.size, 'Incomplete md5sums metadata');
}

function binaryAudit(bytes, sample) {
  arArchive(bytes);
  const temp = mkdtempSync(join(tmpdir(), 'wd-ios9-audit-'));
  try {
    const staged = join(temp, 'package.deb');
    writeFileSync(staged, bytes, { flag: 'wx', mode: 0o600 });
    run('dpkg-deb', ['--info', staged], 128 * 1024);
    const control = tarEntries(run('dpkg-deb', ['--ctrl-tarfile', staged], 256 * 1024),
      new Set(['control', 'md5sums', 'preinst']), new Set(['']));
    check(control.has('control') && !(control.get('control').mode & 0o111), 'Missing or executable Debian control');
    debControl(control.get('control').bytes);
    const preinst = control.get('preinst');
    check(preinst && (preinst.mode & 0o777) === 0o755 && sha(preinst.bytes) === preinstSha256,
      'Missing or modified WordDrizzle-only preinst');
    const paths = [executable, 'Info.plist', sampleName].map(file => prefix + '/' + file);
    const files = tarEntries(run('dpkg-deb', ['--fsys-tarfile', staged], maxArchive),
      new Set(paths), new Set(['', 'Applications', prefix]));
    check(files.size === paths.length, 'Incomplete app payload');
    const [program, info, db] = paths.map(path => files.get(path));
    check((program.mode & 0o111) === 0o111 && !((info.mode | db.mode) & 0o111), 'Incorrect app file permissions');
    verifyMd5(control.get('md5sums'), files);
    appPlist(info.bytes);
    check(db.bytes.equals(sample), 'Packaged sample is not the reviewed synthetic database');
    return macho(program.bytes);
  } finally { rmSync(temp, { recursive: true, force: true }); }
}

try {
  const { values } = parseArgs({ options: {
    'source-only': { type: 'boolean' }, deb: { type: 'string' }, report: { type: 'string' }
  } });
  check((values['source-only'] === true) !== Boolean(values.deb) && values.report?.endsWith('.md'),
    'Use --source-only or --deb FILE.deb, and --report FILE.md');
  debControl(limitedFile(join(root, 'ios9-native', 'control'), 16384));
  appPlist(limitedFile(join(root, 'ios9-native', 'Resources', 'Info.plist'), maxPlist));
  verifyNativeSources();
  const preinst = limitedFile(join(root, 'ios9-native', 'layout', 'DEBIAN', 'preinst'), 8192);
  check(sha(preinst) === preinstSha256, 'Unexpected source preinst contents');
  const sample = knownSample();
  const lines = [
    '# WordDrizzle iOS 9 static audit', '',
    '- Release candidate: native ' + version + ' (build ' + buildVersion + ').',
    '- Source metadata: rootful package ' + appID + ', architecture iphoneos-arm, iPad app, iOS 9.0 minimum.',
    '- Source registration: ' + nativeModules.length + ' header/implementation pairs and main.m; each implementation listed once.',
    '- Info.plist: full-screen iPad; no usage-description keys, background modes, ATS overrides or document sharing.',
    '- Reviewed synthetic sample: SQLite content v1; 2 chapters, 4 paragraphs, 3 definitions.',
    '- Sample SHA-256: ' + sha(sample)
  ];
  if (values.deb) {
    const bytes = limitedFile(values.deb, maxArchive);
    const imported = binaryAudit(bytes, sample);
    lines.push('- Mode: packaged artifact (static audit, PASS).',
      '- Exact payload and control members; only reviewed WordDrizzle preinst accepted by SHA-256; audit does not execute it.',
      '- Thin arm64 MH_EXECUTE and LC_VERSION_MIN_IPHONEOS 9.0.0.',
      '- Known post-iOS-9 blacklist: checked ' + imported + ' undefined external imports and available ObjC names/C strings.',
      '- Ad-hoc signature: SHA-1 code directory plus sealed code pages and empty XML/optional DER entitlements.',
      '- Package SHA-256: ' + sha(bytes));
  } else {
    lines.push('- Mode: source-only metadata and sample audit (PASS).',
      '- No SDK/build was used by this audit; no .deb, Mach-O or signature was verified.');
  }
  lines.push('', 'Static checks do not establish a trusted signer, OS API completeness, installability, startup, or iPad Air 2 performance.');
  mkdirSync(dirname(values.report), { recursive: true });
  writeFileSync(values.report, lines.join('\n') + '\n', { flag: 'wx' });
  console.log(values.deb ? 'Static packaged audit PASS (no device test)' : 'Source-only audit PASS (no binary or device test)');
} catch (error) {
  console.error('iOS 9 audit failed: ' + (error.code ? 'invalid arguments, unavailable tool, or input/output error' : error.message));
  process.exitCode = 1;
}
