# 01 · Migration and rollback baseline

**Cloud gate: reproduced; no migration performed.** 2026-12-29. This is a clean-cloud baseline, not a report on the owner's disks or an iPad acceptance. All three clean detached snapshots had zero staged, tracked-dirty and untracked entries before testing. No remote push, branch deletion, device launch, private book or dictionary was needed.

| Snapshot | Full immutable ref | Scope |
|---|---|---|
| main | aaede6d5a5e63969c515d2d0c36e3e97e6616af4 | Modern React / Vite Web, root build and test targets |
| ios9-native | a11b5bb12e4e072969c9051244d27a53be788a18 | 18-ticket board, native app and SQLite tools |
| ipad-ios9 | c059b0c6db4b1286c6b0a253fae12644aa22b9db | Legacy HTML reader: 5 tracked inputs in ipad/, plus historical root/source/tools; keep this tip for recovery |

Native drift since 6ca982f1e84845a9b07669b7ddeb07a1ba9f2db5: **one** commit, adding 20 documentation files (board, 18 tickets, roadmap; 263 insertions); no client, database or packaging changes. Confirmed via git rev-list --count and git diff --stat. No tracked AGENTS.md in tested source. The gate is upstream of ticket 02/06; no V3 behavior is claimed here.

## Tests at those exact refs

Environment: Linux x86_64 / git 2.56.1 / Node 24.24.0 / npm 11.21.3 / Python 3.12.16. In separate checkouts, install from the corresponding unmodified lockfile using npm ci --no-audit --no-fund. Empty offline npm cache was insufficient; normal npm ci succeeded. Tests used generated fixtures and the tracked native synthetic sample only.

| Target | Commands / input | Observed |
|---|---|---|
| Modern Web | npm run typecheck; node --import tsx --test services/__tests__/*.test.ts; npm run build | 105/105; typecheck and Vite production build passed |
| Chromium / production Web | npm run preview -- --host 127.0.0.1 --port 43171 --strictPort; APP_URL=http://127.0.0.1:43171 BROWSER_CHANNEL=bundled npm run test:browser | Bundled Chromium rev 1255; synthetic EPUB lookup “dog”, rating 3 and CSV, bookmark and preference after reload, phrase/quiz, incremental exports, backup/merge all passed. Dictionaries stubbed by fixture, not a live private dictionary test. |
| Exact reading anchor | With same preview and Playwright browser path: APP_URL=http://127.0.0.1:43171 node progress.mjs /absolute/path/to/main-checkout | Moved Morning → Evening in synthetic two-chapter EPUB; IndexedDB saved CFI changed; full reload and reopening restored **Evening and exactly the same CFI** |
| Native checks | node --check scripts/prepare-native-db.mjs; node scripts/smoke-guard.mjs; node scripts/audit-ios9-deb.mjs --source-only --report /tmp/native-report.md | Passed; 157 tracked/47 native source files, 23 header/implementation pairs plus main. Synthetic SQLite 2 chapters, 4 paragraphs, 3 definitions. Workflow's CRLF-control replay produced identical report. |
| Native data tests | npm run test:sqlite; node --import tsx --test services/__tests__/*.test.ts | SQLite 24/24. Native branch full suite: 34 passed, 1 explicitly skipped (Foundation golden runtime on Linux), 0 failures. |
| Native cross-build | bash native-link.sh NATIVE_CHECKOUT IPHONEOS9_3_SDK CLANG ABS_OUT, all absolute | This node compiled all 24 .m units, then linked a thin arm64 MH_EXECUTE min iOS 9.0. Compiler clang 11.1.0 @ 210562a, Linux iOS 9.3 SDK with the CI liblaunch stub fix. Linker emitted SDK stub platform warnings; full binary audit passed. |
| Package | Built synthetic-data-only gzip .deb from the above binary; node scripts/audit-ios9-deb.mjs --deb ABS_PACKAGE --report ABS_REPORT | Artifact SHA-256 8ce8620b0530b8bc9fbfb71a3eb5090b2b350704f5a45dc6bbb05b7dfb6150ac. See native-artifact-audit.md. Not an installation, release or device test. |

In both package.json files npm test wraps tsx --test. In the cloud sandbox the tsx CLI fails before loading any test because its Unix socket listen is forbidden (EPERM, reproduced in a fresh TMPDIR). The Node runner with the same tsx loader and identical file glob actually executed the suites above. The native cross-build used the same SDK/compiler and source list, manual staging (not invoking the CI Theos workflow). To reproduce staging, put signed binary, Info.plist and bundled synthetic sqlite in Applications/WordDrizzle.app in a fresh staging tree; copy source control file and preinst at mode 0755 into DEBIAN; use the CI pinned ldid -Cadhoc -Hsha1 -S[empty entitlement plist], generate md5sums of three app files, then dpkg-deb -Zgzip --root-owner-group -b STAGE OUT.deb. A .deb digest is for this particular artifact, not a reproducible-signature guarantee. Neither .deb nor SDK is committed.

## Privacy-safe inventory / recovery

Before installing dependencies, clean checkout count: 3; modified/staged/untracked worktree entries: 0 / 0 / 0 on every snapshot. Untracked private reading libraries: 0; untracked dictionary/frequency assets: 0; private learning databases/exports: 0; machine-only tickets: 0 **in these fresh cloud snapshots only**. Tracked migration tickets: 18. The earlier native source includes one intentionally tracked, audited synthetic sample database; it is not private content. Build outputs, node_modules and test browser profiles are not included. The original computer may have additional worktrees, local-only tickets, resources and changes: counts unknown, never interpreted as zero.

Recovery drill: fetch the three tips into refs/remotes/baseline/{main,ios9-native,ipad-ios9} in an independent repository, then run **python3 recovery.py /absolute/path/to/independent-repository**. It creates and verifies a Git bundle, restores all three commits to an empty repository, and separately byte-verifies four synthetic user files after a simulated corruption. A read-only SQLite integrity_check and the restored rating/cursor also match. Test passes; only synthetic copies are created and mutated. This is not a restore of actual customer data.

**Local acceptance, not cloud evidence:** Before moving/replacing any existing local checkout, inventory worktrees, dirty and untracked counts, ignored library/dictionary/learning-database and private-ticket counts (no contents/filenames published), secure an independent offline backup, and test restoration into an empty directory. Keep originals and old tips; a learning JSON export is not a whole-device backup. For iOS 9 record real app launch, lookup/rating and position after restart; monitor device data with synthetic books only. No existing directory cleanup or official release is authorized by this record.
