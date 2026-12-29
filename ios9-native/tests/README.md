# Native regression tests (migration 04)

From root: install the independent fixture tool and native-test dependencies (`npm ci --prefix tools` and `npm ci --prefix ios9-native/tests`); `npm --prefix ios9-native/tests test`. Node 24+ required. The tests use synthetic EPUB, dictionary and temporary SQLite databases; none writes real reading data.

`reference/v2.ts` is the unmodified **test oracle** from ios9-native@a11b5bb:services/nativeSync.ts. It is not modern Web source, not bundled and not an implementation of V3. V2 cross-client behavior is tested here only to quarantine migration regressions. Two YAML tests use the currently selected modern Web wordbook implementation. The migration fixture tests invoke the canonical `tools/prepare-native-db.mjs` (ticket 05).

Run `node ios9-native/scripts/smoke-guard.mjs` after staging or committing tracked sources, and `node ios9-native/scripts/audit-ios9-deb.mjs --source-only --report /tmp/worddrizzle-native-audit.md`, or use the latter with `--deb <gzip-package> --report /tmp/worddrizzle-package-audit.md`. These audits do not install packages or simulate UIKit. The native Makefile and source assets remain from the original branch, including upgrade preinst, sample DB and iOS 9.0 deployment target.
