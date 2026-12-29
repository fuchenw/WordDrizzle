# WordDrizzle iOS 9 static audit

- Source metadata: rootful package com.fuchenw.worddrizzle, architecture iphoneos-arm, iPad app, iOS 9.0 minimum.
- Source registration: 24 header/implementation pairs and main.m; each implementation listed once.
- Info.plist: full-screen iPad; no usage-description keys, background modes, ATS overrides or document sharing.
- Reviewed synthetic sample: SQLite content v1; 2 chapters, 4 paragraphs, 3 definitions.
- Sample SHA-256: 23bab7d1c966e3eea0d1ff30258a518697dd7bd68a8418dcd1e9cb3cd1b35c09
- Mode: packaged artifact (static audit, PASS).
- Exact payload and control members; only reviewed WordDrizzle preinst accepted by SHA-256; audit does not execute it.
- Thin arm64 MH_EXECUTE and LC_VERSION_MIN_IPHONEOS 9.0.0.
- Known post-iOS-9 blacklist: checked 315 undefined external imports and available ObjC names/C strings.
- Ad-hoc signature: SHA-1 code directory plus sealed code pages and empty XML/optional DER entitlements.
- Package SHA-256: bbd038a8a2264c8a8906b1c12c6476b852550d8984e2ca9d618f79e7030b9ca4

Static checks do not establish a trusted signer, OS API completeness, installability, startup, or iPad Air 2 performance.
