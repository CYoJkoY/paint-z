import { closeSync } from 'node:fs';

const mode = process.argv[3];
if (mode === 'no-input') {
  process.stdin.pause();
  setInterval(() => {}, 1000);
} else {
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  const request = JSON.parse(Buffer.concat(chunks));
  if (mode === 'closed-output') {
    closeSync(1);
    closeSync(2);
    setInterval(() => {}, 1000);
  } else if (mode === 'failure') {
    process.stderr.write('fixture failed');
    process.exitCode = 1;
  } else if (mode === 'malformed') process.stdout.write('{not-json');
  else if (mode === 'oversized') process.stdout.write('x'.repeat(128 * 1024));
  else process.stdout.write(JSON.stringify(request));
}
