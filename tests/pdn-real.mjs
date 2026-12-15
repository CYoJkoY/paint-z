import assert from 'node:assert/strict';
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';

const paintNetDirectory = process.env.PAINTNET_DIR;
if (!paintNetDirectory) {
  assert.notEqual(process.env.PAINTZ_REQUIRE_PDN_SAMPLES, '1', 'PAINTNET_DIR is required in CI');
  console.log('SKIP: set PAINTNET_DIR and use a .NET 11 SDK to run the real Paint.NET plugin test');
  process.exit(0);
}

const dotnet = process.env.PAINTZ_DOTNET || 'dotnet';
const plugin = `${paintNetDirectory}/Effects/Flip.dll`;
const output = '.tmp_azskills-work-30a1ce605186e7441c3f75bb08bfc40e75ed92b382d77296919b188c978db3aa-pdn-real-artifacts';
const build = spawnSync(dotnet, ['build', 'pdn-host/PaintZ.RealPdnHost/PaintZ.RealPdnHost.csproj', '--artifacts-path', output, '--nologo'], { encoding: 'utf8' });
assert.equal(build.status, 0, `${build.stdout}\n${build.stderr}`);

const host = `${output}/bin/PaintZ.RealPdnHost/debug/PaintZ.RealPdnHost.dll`;
const fileTypeSampleBuild = spawnSync(dotnet, ['build', 'pdn-host/PaintZ.FileTypeSample/PaintZ.FileTypeSample.csproj', '--artifacts-path', output, '--nologo'], { encoding: 'utf8' });
assert.equal(fileTypeSampleBuild.status, 0, `${fileTypeSampleBuild.stdout}\n${fileTypeSampleBuild.stderr}`);
const fileTypeSample = `${output}/bin/PaintZ.FileTypeSample/debug/PaintZ.FileTypeSample.dll`;
const fileTypeFactory = 'PaintZ.FileTypeSample.PaintZFileTypeFactory';
const fileTypeName = 'PaintZ FileType Sample';
const fileTypeList = spawnSync(dotnet, [host, paintNetDirectory, fileTypeSample], {
  input: JSON.stringify({ protocolVersion: 3, action: 'filetype-list' }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});
assert.equal(fileTypeList.status, 0, fileTypeList.stderr);
assert.deepEqual(JSON.parse(fileTypeList.stdout), {
  protocolVersion: 1,
  fileTypes: [{
    factoryTypeName: 'PaintZ.FileTypeSample.PaintZFileTypeFactory',
    name: 'PaintZ FileType Sample',
    loadExtensions: ['.pzsample'],
    saveExtensions: ['.pzsample'],
  }],
});

const fileTypeHost = (request) => spawnSync(dotnet, [host, paintNetDirectory, fileTypeSample], {
  input: JSON.stringify({ protocolVersion: 3, typeName: fileTypeFactory, fileTypeName, ...request }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0', PAINTZ_DEBUG_STACK: '1' },
});
const fileTypePixels = Buffer.from([
  10, 20, 30, 255, 40, 50, 60, 128,
  70, 80, 90, 64, 0, 0, 0, 0,
]);
const savedFileType = fileTypeHost({
  action: 'filetype-save',
  width: 2,
  height: 2,
  layers: [{ name: 'Base', visible: true, opacity: 0.75, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }],
});
assert.equal(savedFileType.status, 0, savedFileType.stderr);
assert.equal(savedFileType.stdout.includes('\n'), false, 'the bridge must not return partial output');
const savedFileTypeBytes = Buffer.from(JSON.parse(savedFileType.stdout).data, 'base64');
assert.equal(savedFileTypeBytes.subarray(0, 4).toString('latin1'), 'mine');
assert.equal(savedFileTypeBytes.readInt32LE(4), 2);
assert.equal(savedFileTypeBytes.readInt32LE(8), 2);
assert.equal(savedFileTypeBytes.length, 12 + 16 + 16);
assert.deepEqual([...savedFileTypeBytes.subarray(28)], [
  30, 20, 10, 255, 60, 50, 40, 128,
  90, 80, 70, 64, 0, 0, 0, 0,
]);

const defaultPreset = fileTypeHost({ action: 'filetype-options' });
assert.equal(defaultPreset.status, 0, defaultPreset.stderr);
const presetJson = JSON.parse(defaultPreset.stdout);
assert.equal(presetJson.protocolVersion, 1);
assert.equal(presetJson.typeName, fileTypeFactory);
assert.equal(presetJson.fileTypeName, fileTypeName);
assert.match(presetJson.pluginSha256, /^[0-9a-f]{64}$/);
assert.deepEqual(presetJson.options, { AlphaMode: 'preserve', RedOffset: '0' });

const configuredPreset = { ...presetJson, options: { AlphaMode: 'opaque', RedOffset: '25' } };
const configuredSave = fileTypeHost({
  action: 'filetype-save',
  width: 2,
  height: 2,
  layers: [{ name: 'Base', visible: true, opacity: 0.75, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }],
  saveOptions: configuredPreset,
});
assert.equal(configuredSave.status, 0, configuredSave.stderr);
const configuredBytes = Buffer.from(JSON.parse(configuredSave.stdout).data, 'base64');
assert.deepEqual([...configuredBytes.subarray(28)], [
  30, 20, 35, 255, 60, 50, 65, 255,
  90, 80, 95, 255, 0, 0, 25, 255,
]);

const loadedFileType = fileTypeHost({ action: 'filetype-load', data: savedFileTypeBytes.toString('base64') });
assert.equal(loadedFileType.status, 0, loadedFileType.stderr);
const loadedDocument = JSON.parse(loadedFileType.stdout);
assert.equal(loadedDocument.protocolVersion, 1);
assert.equal(loadedDocument.width, 2);
assert.equal(loadedDocument.height, 2);
assert.equal(loadedDocument.layers.length, 1);
assert.deepEqual(Buffer.from(loadedDocument.layers[0].pixels, 'base64'), fileTypePixels);

const cli = process.env.PAINTZ_CLI;
if (cli) {
  const cliRun = (args) => {
    const result = spawnSync(cli, args, { encoding: 'utf8', env: { ...process.env, DOTNET_ReadyToRun: '0' } });
    assert.equal(result.status, 0, `${args.join(' ')}\n${result.stdout}\n${result.stderr}`);
    return result;
  };
  const cliFixture = `${output}/cli-filetype`;
  mkdirSync(cliFixture, { recursive: true });
  const sourceScript = `${cliFixture}/source.txt`;
  const sourceProject = `${cliFixture}/source.pzdoc`;
  const pluginFile = `${cliFixture}/source.pzsample`;
  const loadedProject = `${cliFixture}/loaded.pzdoc`;
  const sourcePng = `${cliFixture}/source.png`;
  const loadedPng = `${cliFixture}/loaded.png`;
  writeFileSync(sourceScript, 'new 2 2\nfill #1e2832ff\n');
  cliRun(['script', sourceScript, sourceProject]);
  cliRun(['pdn-filetype-list', dotnet, host, paintNetDirectory, fileTypeSample]);
  const cliArgs = [dotnet, host, paintNetDirectory, fileTypeSample, fileTypeFactory, fileTypeName];
  cliRun(['pdn-filetype-save', sourceProject, pluginFile, ...cliArgs]);
  cliRun(['pdn-filetype-load', pluginFile, loadedProject, ...cliArgs]);
  cliRun(['export', sourceProject, sourcePng]);
  cliRun(['export', loadedProject, loadedPng]);
  assert.deepEqual(readFileSync(loadedPng), readFileSync(sourcePng), 'CLI FileType round trip must preserve rendered pixels');
  const cliPreset = `${cliFixture}/save-options.json`;
  const cliPresetOutput = `${cliFixture}/default-options.json`;
  cliRun(['pdn-filetype-options', cliPresetOutput, ...cliArgs]);
  const cliPresetJson = JSON.parse(readFileSync(cliPresetOutput, 'utf8'));
  assert.deepEqual(cliPresetJson.options, { AlphaMode: 'preserve', RedOffset: '0' });
  cliPresetJson.options.RedOffset = '25';
  writeFileSync(cliPreset, JSON.stringify(cliPresetJson));
  const normalizedPresetOutput = `${cliFixture}/normalized-options.json`;
  cliRun(['pdn-filetype-options', normalizedPresetOutput, ...cliArgs, cliPreset]);
  assert.deepEqual(JSON.parse(readFileSync(normalizedPresetOutput, 'utf8')).options,
    { AlphaMode: 'preserve', RedOffset: '25' });
  const configuredPluginFile = `${cliFixture}/configured.pzsample`;
  cliRun(['pdn-filetype-save', sourceProject, configuredPluginFile, ...cliArgs, cliPreset]);
  const configuredPluginBytes = readFileSync(configuredPluginFile);
  assert.deepEqual([...configuredPluginBytes.subarray(28)],
    [50, 40, 55, 255, 50, 40, 55, 255, 50, 40, 55, 255, 50, 40, 55, 255],
    'CLI save options must reach the FileType saver');
  const tamperedPreset = `${cliFixture}/tampered-options.json`;
  writeFileSync(tamperedPreset, JSON.stringify({ ...cliPresetJson, options: { ...cliPresetJson.options, Unknown: '1' } }));
  const tampered = spawnSync(cli, ['pdn-filetype-save', sourceProject, `${cliFixture}/rejected.pzsample`, ...cliArgs, tamperedPreset], { encoding: 'utf8' });
  assert.notEqual(tampered.status, 0, 'unknown save options must be rejected');
  assert.equal(existsSync(`${cliFixture}/rejected.pzsample`), false, 'a rejected save must not produce output');
}

const corruptFileType = Buffer.from(savedFileTypeBytes);
corruptFileType[0] = 0;
for (const [label, request] of [
  ['a corrupt header', { action: 'filetype-load', data: corruptFileType.toString('base64') }],
  ['truncated pixel data', { action: 'filetype-load', data: savedFileTypeBytes.subarray(0, -1).toString('base64') }],
  ['an oversized document', { action: 'filetype-load', data: (() => {
    const header = Buffer.from(savedFileTypeBytes.subarray(0, 44));
    header.writeInt32LE(32768, 4);
    header.writeInt32LE(32768, 8);
    return header.toString('base64');
  })() }],
  ['invalid base64', { action: 'filetype-load', data: '!' }],
  ['an unknown FileType', { action: 'filetype-load', fileTypeName: 'Missing', data: savedFileTypeBytes.toString('base64') }],
  ['a mismatched layer length', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.subarray(0, -4).toString('base64') }] }],
  ['an invalid layer opacity', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1.5, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }] }],
  ['an invalid blend mode', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1, blendMode: 'Nope', pixels: fileTypePixels.toString('base64') }] }],
  ['multiple layers for a single-layer sample', { action: 'filetype-save', width: 2, height: 2,
    layers: [
      { name: 'Base', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') },
      { name: 'Top', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') },
    ] }],
  ['an unknown save option', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }],
    saveOptions: { ...presetJson, options: { ...presetJson.options, Unknown: '1' } } }],
  ['an out-of-range save option', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }],
    saveOptions: { ...presetJson, options: { ...presetJson.options, RedOffset: '256' } } }],
  ['a preset from another plugin build', { action: 'filetype-save', width: 2, height: 2,
    layers: [{ name: 'Base', visible: true, opacity: 1, blendMode: 'Normal', pixels: fileTypePixels.toString('base64') }],
    saveOptions: { ...presetJson, pluginSha256: '0'.repeat(64) } }],
]) {
  const failure = fileTypeHost(request);
  assert.notEqual(failure.status, 0, `${label} must be rejected`);
  assert.equal(failure.stdout, '', `${label} must not return partial output`);
}

console.log('PASS: FileType discovery, byte and pixel round trip, rejected inputs');
assert.ok(existsSync(plugin), `Paint.NET Flip.dll not found: ${plugin}`);
const pluginDirectory = `${output}/real-plugin`;
mkdirSync(pluginDirectory, { recursive: true });
const pluginCopy = `${pluginDirectory}/Flip.dll`;
copyFileSync(plugin, pluginCopy);
for (const name of readdirSync(paintNetDirectory).filter((entry) => entry.endsWith('.dll'))) {
  copyFileSync(`${paintNetDirectory}/${name}`, `${pluginDirectory}/${name}`);
}
const source = [
  10, 20, 30, 255, 40, 50, 60, 128, 70, 80, 90, 64,
  100, 110, 120, 255, 130, 140, 150, 128, 160, 170, 180, 64,
];
const request = {
  protocolVersion: 3,
  typeName: 'Flip.FlipHEffect',
  width: 3,
  height: 2,
  roi: { x: 0, y: 0, width: 3, height: 2 },
  properties: {},
  pixels: Buffer.from(source).toString('base64'),
};
const result = spawnSync(dotnet, [host, paintNetDirectory, pluginCopy], {
  input: JSON.stringify(request),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});
assert.equal(result.status, 0, result.stderr);
const response = JSON.parse(result.stdout);
assert.equal(response.protocolVersion, 1);
assert.equal(response.width, 3);
assert.equal(response.height, 2);
assert.deepEqual([...Buffer.from(response.pixels, 'base64')], [
  70, 80, 90, 64, 40, 50, 60, 128, 10, 20, 30, 255,
  160, 170, 180, 64, 130, 140, 150, 128, 100, 110, 120, 255,
]);

const describe = (typeName, pluginPath) => spawnSync(dotnet, [host, paintNetDirectory, pluginPath], {
  input: JSON.stringify({ protocolVersion: 3, action: 'describe', typeName }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});

const flipDescription = describe('Flip.FlipHEffect', pluginCopy);
assert.equal(flipDescription.status, 0, flipDescription.stderr);
assert.deepEqual(JSON.parse(flipDescription.stdout).properties, []);

function checkCatalog(run) {
  const list = (path) => {
    const result = run('pdn-list', dotnet, host, paintNetDirectory, path);
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(result.stdout).effects;
  };
  assert.ok(list(pluginCopy).includes(request.typeName));
  const sampleBuild = spawnSync(dotnet, ['build', 'pdn-host/PaintZ.ClassicSample/PaintZ.ClassicSample.csproj', '--artifacts-path', output, '--nologo'], { encoding: 'utf8' });
  assert.equal(sampleBuild.status, 0, `${sampleBuild.stdout}\n${sampleBuild.stderr}`);
  const folder = `${output}/bin/PaintZ.ClassicSample/debug`;
  const sample = `${folder}/PaintZ.ClassicSample.dll`;
  const names = list(sample);
  assert.deepEqual(names, ['PaintZ.ClassicSample.ConstructorProbe', 'PaintZ.ClassicSample.InvertRed', 'PaintZ.ClassicSample.SwapRedBlue', 'PaintZ.ClassicSample.TypedPropertyProbe', 'PaintZ.ClassicSample.VectorOffset']);
  assert.deepEqual(list(`${folder}/PaintZ.SampleChannels.dll`), []);
  const rejected = describe('PaintZ.ClassicSample.Unrelated', sample);
  assert.notEqual(rejected.status, 0);
  assert.match(rejected.stderr, /public classic Paint.NET effect/);
  checkSamplePixels(run, sample, names);
}

function checkSamplePixels(run, sample, names) {
  const input = `${output}/channels.ppm`;
  const image = `${output}/processed.ppm`;
  const header = 'P6\n2 1\n255\n';
  const ppm = (pixels) => Buffer.concat([Buffer.from(header), Buffer.from(pixels)]);
  writeFileSync(input, ppm([40, 60, 80, 120, 140, 160]));
  const apply = (path, name, ...properties) => run('pdn-effect', input, image, dotnet, host, paintNetDirectory, path, name, ...properties);
  const swapped = apply(sample, names[2]);
  assert.equal(swapped.status, 0, swapped.stderr);
  assert.deepEqual(readFileSync(image), ppm([80, 60, 40, 160, 140, 120]));
  const inverted = apply(sample, names[1]);
  assert.equal(inverted.status, 0, inverted.stderr);
  const expected = ppm([215, 60, 80, 135, 140, 160]);
  assert.deepEqual(readFileSync(image), expected);
  const isolated = `${output}/PaintZ.ClassicSample.dll`;
  copyFileSync(sample, isolated);
  assert.notEqual(apply(isolated, names[1]).status, 0);
  assert.notEqual(apply(sample, names[0]).status, 0);
  assert.deepEqual(readFileSync(image), expected, 'missing helper or failed constructor preserves the previous export');

  const typedDescription = run('pdn-describe', dotnet, host, paintNetDirectory, sample, names[3]);
  assert.equal(typedDescription.status, 0, typedDescription.stderr);
  assert.deepEqual(JSON.parse(typedDescription.stdout).properties.find(({ name }) => name === 'Tint').choices, ['Red', 'Green', 'Blue']);
  assert.deepEqual(JSON.parse(typedDescription.stdout).properties.map(({ name, kind, defaultValue, minimumValue, maximumValue }) => ({ name, kind, defaultValue, minimumValue, maximumValue })).sort((left, right) => left.name.localeCompare(right.name)), [
    { name: 'Channel', kind: 'string', defaultValue: 'Tint', minimumValue: null, maximumValue: null },
    { name: 'Enabled', kind: 'boolean', defaultValue: 'True', minimumValue: null, maximumValue: null },
    { name: 'Steps', kind: 'number', defaultValue: '2', minimumValue: 0, maximumValue: 10 },
    { name: 'Tint', kind: 'enum', defaultValue: 'Red', minimumValue: null, maximumValue: null },
  ]);
  const typedRequest = {
    protocolVersion: 3,
    typeName: names[3],
    width: 1,
    height: 1,
    roi: { x: 0, y: 0, width: 1, height: 1 },
    properties: { Steps: 3, Enabled: 0 },
    pixels: Buffer.from([40, 60, 80, 255]).toString('base64'),
  };
  for (const enabled of [0, 1]) {
    const typedRender = spawnSync(dotnet, [host, paintNetDirectory, sample], {
      input: JSON.stringify({ ...typedRequest, properties: { Steps: 3, Enabled: enabled } }),
      encoding: 'utf8',
      env: { ...process.env, DOTNET_ReadyToRun: '0' },
    });
    assert.equal(typedRender.status, 0, typedRender.stderr);
    assert.deepEqual([...Buffer.from(JSON.parse(typedRender.stdout).pixels, 'base64')], [enabled ? 43 : 40, 60, 80, 255]);
  }
  const disabled = apply(sample, names[3], 'Enabled=false', 'Tint=Green');
  assert.equal(disabled.status, 0, disabled.stderr);
  assert.deepEqual(readFileSync(image), readFileSync(input));
  const blue = ppm([40, 60, 83, 120, 140, 163]);
  for (const tint of ['Blue', 9]) {
    const tinted = apply(sample, names[3], 'Steps=3', 'Enabled=true', `Tint=${tint}`);
    assert.equal(tinted.status, 0, tinted.stderr);
    assert.deepEqual(readFileSync(image), blue, 'enum member names and underlying values select the same channel');
  }
  const stringChannel = apply(sample, names[3], 'Steps=3', 'Channel=Blue');
  assert.equal(stringChannel.status, 0, stringChannel.stderr);
  assert.deepEqual(readFileSync(image), blue, 'string properties can configure the real classic effect');
  const invalidStringChannel = spawnSync(dotnet, [host, paintNetDirectory, sample], {
    input: JSON.stringify({ ...typedRequest, properties: { Channel: true } }),
    encoding: 'utf8',
    env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.notEqual(invalidStringChannel.status, 0, 'string properties reject non-string JSON values');
  assert.equal(invalidStringChannel.stdout, '', 'invalid string properties produce no partial output');
  assert.notEqual(apply(sample, names[3], 'Tint=2').status, 0, 'choice indices are not enum values');
  assert.deepEqual(readFileSync(image), blue, 'invalid enum preserves the last export');
  for (const [name, tint] of [['Tint', 'Purple'], ['Tint', '9'], ['Tint', 'Red,Blue'], ['Tint', 3], ['Tint', 0.5], ['Tint', true], ['Steps', 'three'], ['Enabled', 'yes']]) {
    const rejected = spawnSync(dotnet, [host, paintNetDirectory, sample], {
      input: JSON.stringify({ ...typedRequest, properties: { [name]: tint } }),
      encoding: 'utf8',
      env: { ...process.env, DOTNET_ReadyToRun: '0' },
    });
    assert.notEqual(rejected.status, 0, `invalid ${name}=${tint} must fail`);
    assert.equal(rejected.stdout, '', 'invalid typed properties must not return partial output');
  }
  for (const value of [1.5, 1e100]) {
    const invalid = spawnSync(dotnet, [host, paintNetDirectory, sample], {
      input: JSON.stringify({ ...typedRequest, properties: { Steps: value } }),
      encoding: 'utf8',
      env: { ...process.env, DOTNET_ReadyToRun: '0' },
    });
    assert.notEqual(invalid.status, 0, `invalid integer property value ${value} must fail`);
    assert.equal(invalid.stdout, '', 'invalid integer properties must not return partial output');
  }
  for (const value of [-1, 11]) {
    const outsideDeclaredRange = spawnSync(dotnet, [host, paintNetDirectory, sample], {
      input: JSON.stringify({ ...typedRequest, properties: { Steps: value } }),
      encoding: 'utf8',
      env: { ...process.env, DOTNET_ReadyToRun: '0' },
    });
    assert.notEqual(outsideDeclaredRange.status, 0, `Steps=${value} must respect Paint.NET's declared bounds`);
    assert.equal(outsideDeclaredRange.stdout, '', 'out-of-range properties must not return partial output');
  }
  const invalidBoolean = spawnSync(dotnet, [host, paintNetDirectory, sample], {
    input: JSON.stringify({ ...typedRequest, properties: { Enabled: 2 } }),
    encoding: 'utf8',
    env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.notEqual(invalidBoolean.status, 0, 'boolean properties must not accept arbitrary non-zero values');
  assert.equal(invalidBoolean.stdout, '', 'invalid boolean properties must not return partial output');
  const vector = 'PaintZ.ClassicSample.VectorOffset';
  const description = run('pdn-describe', dotnet, host, paintNetDirectory, sample, vector);
  assert.equal(description.status, 0, description.stderr);
  const [offset] = JSON.parse(description.stdout).properties;
  assert.equal(offset.kind, 'vector2');
  assert.deepEqual(offset.vectorDefault, [0, 0]);
  assert.deepEqual(offset.vectorMinimum, [-1, -2]);
  assert.deepEqual(offset.vectorMaximum, [1, 2]);
  const shifted = apply(sample, vector, 'Offset:=[-0.5,0]');
  assert.equal(shifted.status, 0, shifted.stderr);
  const shiftedPixels = ppm([120, 140, 160, 120, 140, 160]);
  assert.deepEqual(readFileSync(image), shiftedPixels);
  for (const value of ['[1.5,0]', '[0,-3]', '[0]', '[true,0]', '[[0],1]', '[1,2,3]', 'false']) {
    assert.notEqual(apply(sample, vector, `Offset:=${value}`).status, 0, `invalid offset ${value}`);
    assert.deepEqual(readFileSync(image), shiftedPixels);
  }
  const vertical = spawnSync(dotnet, [host, paintNetDirectory, sample], {
    input: JSON.stringify({ ...typedRequest, typeName: vector, height: 2, roi: { x: 0, y: 0, width: 1, height: 2 },
      properties: { Offset: [0, 2] }, pixels: Buffer.from([1, 2, 3, 255, 4, 5, 6, 255]).toString('base64') }),
    encoding: 'utf8', env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.equal(vertical.status, 0, vertical.stderr);
  assert.deepEqual([...Buffer.from(JSON.parse(vertical.stdout).pixels, 'base64')], [1, 2, 3, 255, 1, 2, 3, 255]);
  console.log('PASS: classic effects and FileType factory discovery, independent DLL, pixel output and failure handling');
}

if (process.env.PAINTZ_CLI || process.env.PAINTZ_REQUIRE_PDN_SAMPLES === '1') {
  const cli = process.env.PAINTZ_CLI;
  assert.ok(cli && existsSync(cli), 'CI must build the Zig CLI for real plugin integration');
  const run = (...args) => spawnSync(cli, args, {
    env: { ...process.env, DOTNET_ReadyToRun: '0' }, encoding: 'utf8', timeout: 60000,
  });
  checkCatalog(run);
  const script = `${output}/offset.txt`;
  const project = `${output}/offset.pzdoc`;
  const image = `${output}/offset.ppm`;
  const prepare = (locked) => {
    writeFileSync(script, [
      'new 6 2',
      'json {"op":"add_group"}',
      `json {"op":"layer","offset_x":2,"locked":${locked}}`,
      'add-layer Child',
      'fill #00ff00',
      'rect #ff0000 1 0 2 2 filled',
      'rect #ffff00 3 0 4 2 filled',
      'rect #0000ff 4 0 5 2 filled',
      'json {"op":"layer","parent":2,"offset_x":-1}',
      'select-rect 2 0 6 2',
      'select-rect 3 0 4 2 subtract',
    ].join('\n'));
    const created = run('script', script, project);
    assert.equal(created.status, 0, created.stderr);
  };
  const flip = () => run('pdn-effect', project, image, dotnet, host, paintNetDirectory, pluginCopy, request.typeName);
  prepare(false);
  const flipped = flip();
  assert.equal(flipped.status, 0, flipped.stderr);
  const expectedRow = Buffer.from('ffffff00ff000000ff00ff0000ff00ff0000', 'hex');
  const expected = Buffer.concat([Buffer.from('P6\n6 2\n255\n'), expectedRow, expectedRow]);
  assert.deepEqual(readFileSync(image), expected, 'Flip uses layer-local bounds and preserves the hole in the mask');
  prepare(true);
  const locked = flip();
  assert.notEqual(locked.status, 0);
  assert.match(locked.stderr, /LayerLocked/);
  assert.deepEqual(readFileSync(image), expected, 'a rejected edit must preserve the previous export');
  console.log('PASS: Zig CLI, nested offsets, non-rectangular selection, real Flip.dll and locked group rollback');
}

const malformed = spawnSync(dotnet, [host, paintNetDirectory, pluginCopy], {
  input: JSON.stringify({ ...request, pixels: Buffer.from([1, 2]).toString('base64') }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});
assert.notEqual(malformed.status, 0, 'invalid images must fail before plugin execution');
assert.equal(malformed.stdout, '', 'failed plugin calls must not return partial output');

const badRoi = spawnSync(dotnet, [host, paintNetDirectory, pluginCopy], {
  input: JSON.stringify({ ...request, roi: { x: 2, y: 0, width: 2, height: 2 } }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});
assert.notEqual(badRoi.status, 0, 'regions outside the surface must be rejected');
assert.equal(badRoi.stdout, '', 'rejected regions must not return partial output');

const unknownProperty = spawnSync(dotnet, [host, paintNetDirectory, pluginCopy], {
  input: JSON.stringify({ ...request, properties: { Radius: 1 } }),
  encoding: 'utf8',
  env: { ...process.env, DOTNET_ReadyToRun: '0' },
});
assert.notEqual(unknownProperty.status, 0, 'properties the effect does not expose must be rejected');
assert.equal(unknownProperty.stdout, '', 'rejected properties must not return partial output');

const blurPlugin = `${paintNetDirectory}/Effects/GaussianBlurPlus.dll`;
if (process.env.PAINTZ_REQUIRE_PDN_SAMPLES === '1') {
  assert.ok(existsSync(blurPlugin), `Required Paint.NET GaussianBlurPlus.dll not found: ${blurPlugin}`);
}
if (existsSync(blurPlugin)) {
  const description = describe('GaussianBlurPlusEffect.GaussianBlurPlusEffectPlugin', blurPlugin);
  assert.equal(description.status, 0, description.stderr);
  const metadata = JSON.parse(description.stdout);
  assert.equal(metadata.protocolVersion, 1);
  assert.equal(metadata.typeName, 'GaussianBlurPlusEffect.GaussianBlurPlusEffectPlugin');
  assert.ok(metadata.properties.some(({ name, kind }) => name === 'Amount1' && kind === 'number'),
    'property-based effects expose discoverable numeric parameters');
  for (const property of metadata.properties) {
    assert.equal(typeof property.defaultValue, 'string');
    assert.ok(['number', 'boolean', 'enum', 'string', 'unsupported'].includes(property.kind));
    assert.ok(Array.isArray(property.choices));
  }

  const split = Buffer.alloc(4 * 4 * 4);
  for (let y = 0; y < 4; y++) for (let x = 0; x < 4; x++) {
    const offset = (y * 4 + x) * 4;
    if (x < 2) split[offset] = 255; else split[offset + 2] = 255;
    split[offset + 3] = 255;
  }
  const blurRequest = {
    protocolVersion: 3,
    typeName: 'GaussianBlurPlusEffect.GaussianBlurPlusEffectPlugin',
    width: 4,
    height: 4,
    roi: { x: 0, y: 0, width: 4, height: 4 },
    properties: { Amount1: 4 },
    pixels: split.toString('base64'),
  };
  const blurred = spawnSync(dotnet, [host, paintNetDirectory, blurPlugin], {
    input: JSON.stringify(blurRequest),
    encoding: 'utf8',
    env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.equal(blurred.status, 0, blurred.stderr);
  const blurPixels = Buffer.from(JSON.parse(blurred.stdout).pixels, 'base64');
  const row = [...blurPixels.subarray(0, 16)];
  assert.ok(row[0] > 0 && row[0] < 255 && row[2] > 0 && row[2] < 255,
    'the property-based plugin must blend red into blue across the row');
  assert.ok(row[0] > row[12], 'red fades away from the red half of the image');

  const invalidNumericProperty = spawnSync(dotnet, [host, paintNetDirectory, blurPlugin], {
    input: JSON.stringify({ ...blurRequest, properties: { Amount1: 1e300 } }),
    encoding: 'utf8',
    env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.notEqual(invalidNumericProperty.status, 0, 'numeric values that cannot be represented by the plugin property type must fail');
  assert.equal(invalidNumericProperty.stdout, '', 'invalid numeric values must not return partial output');

  const unconfigured = spawnSync(dotnet, [host, paintNetDirectory, blurPlugin], {
    input: JSON.stringify({ ...blurRequest, properties: {} }),
    encoding: 'utf8',
    env: { ...process.env, DOTNET_ReadyToRun: '0' },
  });
  assert.equal(unconfigured.status, 0, unconfigured.stderr);
  console.log('PASS: actual Paint.NET Flip.dll plus property discovery and GaussianBlurPlus rendering under the .NET 11 host');
} else {
  console.log('PASS: actual Paint.NET Flip.dll, propertyless effect discovery, .NET 11 host, 3x2 RGBA output, property rejection and failure atomicity');
}
