// Migration-only compatibility entry; canonical implementation is in tools/.
export * from '../tools/prepare-native-db.mjs';
import { runCli } from '../tools/prepare-native-db.mjs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) await runCli();
