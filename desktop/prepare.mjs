import { cp, readFile, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const desktopDirectory = dirname(fileURLToPath(import.meta.url));
const repositoryDirectory = resolve(desktopDirectory, '..');
const manifest = await readFile(resolve(repositoryDirectory, 'build.zig.zon'), 'utf8');
const version = manifest.match(/\.version\s*=\s*"([^"]+)"/)?.[1];
if (!version) throw new Error('Cannot read the package version from build.zig.zon');

const packagePath = resolve(desktopDirectory, 'package.json');
const packageManifest = JSON.parse(await readFile(packagePath, 'utf8'));
packageManifest.version = version;
await writeFile(packagePath, `${JSON.stringify(packageManifest, null, 2)}\n`);
await cp(resolve(repositoryDirectory, 'zig-out/web'), resolve(desktopDirectory, 'web'), { recursive: true });
