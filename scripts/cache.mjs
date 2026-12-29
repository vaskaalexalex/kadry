import { createHash } from 'node:crypto';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
const files = readdirSync('web', { recursive: true, withFileTypes: true })
  .filter((entry) => entry.isFile() && !entry.name.startsWith('.') && entry.name !== 'sw.js')
  .map((entry) => './' + (entry.parentPath + '/' + entry.name).slice(4))
  .concat('./kadry.wasm')
  .sort();
const hash = createHash('sha256');
for (const path of files) hash.update(path).update(readFileSync('dist/' + path));
const source = readFileSync('web/sw.js', 'utf8');
const version = hash.update(source).digest('hex').slice(0, 16);
writeFileSync(
  'dist/sw.js',
  source.replace('__VERSION__', version).replace('__PRECACHE_FILES__', JSON.stringify(files)),
);
