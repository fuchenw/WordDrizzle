# WordDrizzle iOS 9 static audit

- Release candidate: native 0.9.0 (build 11).
- Source metadata: rootful package com.fuchenw.worddrizzle, architecture iphoneos-arm, iPad app, iOS 9.0 minimum.
- Source registration: 25 header/implementation pairs and main.m; each implementation listed once.
- Info.plist: full-screen iPad; no usage-description keys, background modes, ATS overrides or document sharing.
- Reviewed synthetic sample: SQLite content v1; 2 chapters, 4 paragraphs, 3 definitions.
- Sample SHA-256: 23bab7d1c966e3eea0d1ff30258a518697dd7bd68a8418dcd1e9cb3cd1b35c09
- Mode: packaged artifact (static audit, PASS).
- Exact payload and control members; only reviewed WordDrizzle preinst accepted by SHA-256; audit does not execute it.
- Thin arm64 MH_EXECUTE and LC_VERSION_MIN_IPHONEOS 9.0.0.
- Known post-iOS-9 blacklist: checked 317 undefined external imports and available ObjC names/C strings.
- Ad-hoc signature: SHA-1 code directory plus sealed code pages and empty XML/optional DER entitlements.
- Package SHA-256: 32ad68780703440b20447b6a2da6595b07d7fde75604fccf1eefa9af8366fe11

Static checks do not establish a trusted signer, OS API completeness, installability, startup, or iPad Air 2 performance.
