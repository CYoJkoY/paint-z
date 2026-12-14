import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';

const dotnet = process.env.DOTNET || 'dotnet';
const output = process.env.PAINTZ_TEST_ARTIFACTS ?? '.tmp_azskills-work-30a1ce605186e7441c3f75bb08bfc40e75ed92b382d77296919b188c978db3aa-pdn-artifacts';
const build = (project) => {
  const result = spawnSync(dotnet, ['build', project, '--artifacts-path', output, '--nologo'], { encoding: 'utf8' });
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
};

build('pdn-host/PaintZ.PdnHost/PaintZ.PdnHost.csproj');
build('pdn-host/PaintZ.SamplePlugin/PaintZ.SamplePlugin.csproj');

const host = `${output}/bin/PaintZ.PdnHost/debug/PaintZ.PdnHost.dll`;
const plugin = `${output}/bin/PaintZ.SamplePlugin/debug/PaintZ.SamplePlugin.dll`;
const request = {
  protocolVersion: 1,
  effectId: 'paintz.sample.invert',
  width: 2,
  height: 1,
  pixels: Buffer.from([12, 34, 56, 255, 200, 150, 100, 128]).toString('base64'),
  properties: {},
};
const run = (value) => spawnSync(dotnet, [host, plugin], { input: JSON.stringify(value), encoding: 'utf8' });

const result = run(request);
assert.equal(result.status, 0, result.stderr);
const response = JSON.parse(result.stdout);
assert.equal(response.protocolVersion, 1);
assert.equal(response.width, 2);
assert.equal(response.height, 1);
assert.deepEqual([...Buffer.from(response.pixels, 'base64')], [243, 221, 199, 255, 55, 105, 155, 128]);

const malformed = run({ ...request, pixels: Buffer.from([1, 2]).toString('base64') });
assert.notEqual(malformed.status, 0, 'invalid input must fail before invoking an effect');
assert.equal(malformed.stdout, '', 'failed plugin requests must not return a partial surface');

const quarter = run({ ...request, properties: { Amount: 0.25 } });
assert.equal(quarter.status, 0, quarter.stderr);
assert.deepEqual([...Buffer.from(JSON.parse(quarter.stdout).pixels, 'base64')], [70, 81, 92, 255, 164, 139, 114, 128]);

const outOfRange = run({ ...request, properties: { Amount: 2 } });
assert.notEqual(outOfRange.status, 0, 'effect property constraints must reject invalid values');
assert.equal(outOfRange.stdout, '', 'failed effect requests must not return a partial surface');

const described = run({ protocolVersion: 1, action: 'describe', effectId: 'paintz.sample.invert' });
assert.equal(described.status, 0, described.stderr);
const description = JSON.parse(described.stdout);
assert.equal(description.protocolVersion, 1);
assert.equal(description.effectId, 'paintz.sample.invert');
assert.deepEqual(description.properties, [{ name: 'Amount', kind: 'number', defaultValue: '1' }]);

const unknownAction = run({ ...request, action: 'erase' });
assert.notEqual(unknownAction.status, 0, 'unknown host actions must be rejected');
assert.equal(unknownAction.stdout, '', 'rejected actions must not return partial output');
console.log('PASS: separate-process .NET effect protocol, sample plugin, properties, RGBA validation and failure atomicity');
