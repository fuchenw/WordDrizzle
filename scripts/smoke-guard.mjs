import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { join, posix } from 'node:path';

const FORBIDDEN_PREFIXES = [
  'data/',
  'public/',
  'dist-ipad/',
  'runtime/',
  'local_private/',
  'sdks/',
  'ios9-native/.theos/',
  'ios9-native/packages/',
  'ios9-native/obj/'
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
  '.mdd'
];

const SQLITE_ALLOWLIST = new Set([
  'ios9-native/Resources/sample_content.sqlite'
]);

const IOS10_BLACKLIST = [
  'safeAreaLayoutGuide',
  'safeAreaInsets',
  'UIImpactFeedbackGenerator',
  'UIGraphicsImageRenderer'
];

const PRIVACY_PATH_PATTERNS = [
  /\/Users\/[^\s"'`]+/,
  /\/home\/[^\s"'`]+/,
  /[A-Za-z]:\\Users\\[^\s"'`]+/
];

function listTrackedFiles() {
  const output = execFileSync('git', ['ls-files', '-z'], { encoding: 'utf8' });
  return output.split('\0').filter(Boolean).map(p => p.replace(/\\/g, '/'));
}

function checkTrackedPrivacy(files, violations) {
  for (const file of files) {
    const lower = file.toLowerCase();
    for (const prefix of FORBIDDEN_PREFIXES) {
      if (lower.startsWith(prefix.toLowerCase())) {
        violations.push(`Tracked path in forbidden directory (${prefix}): ${file}`);
      }
    }

    const base = posix.basename(lower);
    if (base === '.env' || base.startsWith('.env.')) {
      violations.push(`Tracked env file: ${file}`);
    }

    if (lower.includes('.sdk/')) {
      violations.push(`Tracked SDK path: ${file}`);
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

function collectSourceFiles(dir, result = []) {
  if (!existsSync(dir)) return result;
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) {
      collectSourceFiles(full, result);
    } else if (/\.(h|m|mm)$/i.test(entry.name)) {
      result.push(full);
    }
  }
  return result;
}

function checkIos9Native(violations) {
  if (!existsSync('ios9-native')) {
    return { checked: false, sourceCount: 0 };
  }

  const plistPath = join('ios9-native', 'Resources', 'Info.plist');
  if (!existsSync(plistPath)) {
    violations.push(`Missing ${plistPath}`);
  } else {
    const plist = readFileSync(plistPath, 'utf8');
    if (!/<key>\s*MinimumOSVersion\s*<\/key>[\s\S]*?<string>\s*9\.0\s*<\/string>/i.test(plist)) {
      violations.push(`${plistPath} must declare <key>MinimumOSVersion</key> with 9.0`);
    }
  }

  const controlPath = join('ios9-native', 'control');
  if (!existsSync(controlPath)) {
    violations.push(`Missing ${controlPath}`);
  } else {
    const control = readFileSync(controlPath, 'utf8');
    if (!/^Architecture:\s*iphoneos-arm\b/m.test(control)) {
      violations.push(`${controlPath} must declare Architecture: iphoneos-arm`);
    }
  }

  const sourcesDir = join('ios9-native', 'Sources');
  const sourceFiles = collectSourceFiles(sourcesDir);
  for (const file of sourceFiles) {
    const content = readFileSync(file, 'utf8');
    const lines = content.split(/\r?\n/);
    lines.forEach((line, idx) => {
      for (const api of IOS10_BLACKLIST) {
        if (line.includes(api) && !/respondsToSelector|@available|NSClassFromString/.test(line)) {
          violations.push(`Unprotected iOS 10+ API "${api}" in ${file}:${idx + 1}`);
        }
      }
      for (const pattern of PRIVACY_PATH_PATTERNS) {
        if (pattern.test(line)) {
          violations.push(`Hardcoded local user path in ${file}:${idx + 1}`);
        }
      }
    });
  }

  return { checked: true, sourceCount: sourceFiles.length };
}

const trackedFiles = listTrackedFiles();
const violations = [];
checkTrackedPrivacy(trackedFiles, violations);
const ios9Result = checkIos9Native(violations);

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
