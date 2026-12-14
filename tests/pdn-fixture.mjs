import { closeSync } from 'node:fs';

const mode = process.argv[3];
if (mode === 'no-input') {
  process.stdin.pause();
  setInterval(() => {}, 1000);
} else {
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  const request = JSON.parse(Buffer.concat(chunks));
  if (request.protocolVersion !== 3) process.exit(2);
  if (request.action === 'describe') {
    const description = { protocolVersion: 1, typeName: request.typeName, properties: [{ name: 'Amount1', kind: 'number', defaultValue: '2', choices: [] }] };
    if (mode === 'describe-bad-type') process.stdout.write(JSON.stringify({ ...description, typeName: 'Other.Effect' }));
    else if (mode === 'describe-bad-kind') process.stdout.write(JSON.stringify({ ...description, properties: [{ name: 'Amount1', kind: 'mystery', defaultValue: '2', choices: [] }] }));
    else process.stdout.write(JSON.stringify(description));
    process.exit(0);
  }
  if (!request.roi || typeof request.properties !== 'object') process.exit(2);
  if (mode === 'closed-output') {
    closeSync(1);
    closeSync(2);
    setInterval(() => {}, 1000);
  } else if (mode === 'failure') {
    process.stderr.write('fixture failed');
    process.exitCode = 1;
  } else if (mode === 'malformed') process.stdout.write('{not-json');
  else if (mode === 'oversized') process.stdout.write('x'.repeat(128 * 1024));
  else if (mode === 'invert-selection') {
    const { x, y, width, height } = request.roi;
    if (x !== 0 || y !== 0 || width !== 4 || height !== 1) process.exit(2);
    const pixels = Buffer.from(request.pixels, 'base64');
    for (let index = 0; index < pixels.length; index += 4) {
      pixels[index] = 255 - pixels[index];
      pixels[index + 1] = 255 - pixels[index + 1];
      pixels[index + 2] = 255 - pixels[index + 2];
    }
    process.stdout.write(JSON.stringify({ ...request, protocolVersion: 1, pixels: pixels.toString('base64') }));
  } else process.stdout.write(JSON.stringify({ ...request, protocolVersion: 1 }));
}
