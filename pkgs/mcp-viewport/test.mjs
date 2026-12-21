/**
 * End-to-end check of the MCP stdio server with fake clients: no session, no
 * compositor. Verifies the JSON-RPC surface, the fused capture and dedup
 * paths, window addressing, capture_after merging, and that an aborted batch
 * leaves no input held.
 */
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateSync } from 'node:zlib';

const here = dirname(fileURLToPath(import.meta.url));
const server = join(here, 'server.mjs');

// The flake copies the pinned dsh-tool-viewport src/ beside server.mjs. A
// repository checkout has no src/ (the modules belong to the pinned plugin),
// so point the server and this test at the pinned package in the store.
let srcDir;
if (!existsSync(join(here, 'src', 'messages.mjs'))) {
  const repoRoot = resolve(here, '..', '..');
  const out = execFileSync('nix', ['build', '--no-link', '--print-out-paths', `path:${repoRoot}#dsh-tool-viewport`], {
    encoding: 'utf8',
  }).trim().split('\n').pop();
  srcDir = join(out, 'lib', 'dsh-tool-viewport', 'src');
}

const PNG_1X1 = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==', 'base64');

const CRC_TABLE = (() => {
  const table = new Uint32Array(256);
  for (let n = 0; n < 256; n += 1) {
    let c = n;
    for (let k = 0; k < 8; k += 1) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    table[n] = c >>> 0;
  }
  return table;
})();

function crc32(buffer) {
  let c = 0xffffffff;
  for (let i = 0; i < buffer.length; i += 1) c = CRC_TABLE[(c ^ buffer[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const typeBuffer = Buffer.from(type, 'latin1');
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(Buffer.concat([typeBuffer, data])) >>> 0);
  return Buffer.concat([length, typeBuffer, data, crc]);
}

function makePng(width, height) {
  const signature = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = 2;
  const stride = width * 3;
  const raw = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y += 1) {
    const row = y * (stride + 1);
    raw[row] = 0;
    for (let x = 0; x < width; x += 1) {
      const at = row + 1 + x * 3;
      raw[at] = (x * 13 + y * 7) & 0xff;
      raw[at + 1] = (x * 29 + y * 11) & 0xff;
      raw[at + 2] = (x * 3 + y * 17) & 0xff;
    }
  }
  return Buffer.concat([
    signature,
    pngChunk('IHDR', header),
    pngChunk('IDAT', deflateSync(raw)),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

function pngDims(buffer) {
  return { width: buffer.readUInt32BE(16), height: buffer.readUInt32BE(20) };
}

const temp = mkdtempSync(join(tmpdir(), 'mcp-viewport-test-'));
const log = join(temp, 'viewport.log');
const grimLog = join(temp, 'grim.log');
const windowsFile = join(temp, 'windows.json');
const outputsFile = join(temp, 'outputs.json');
const pngFile = join(temp, 'shot.png');
const stateFile = join(temp, 'seat-state.json');
const blockFile = join(temp, 'blocked');
const fakeViewport = join(temp, 'fake-viewport');
const fakeGrim = join(temp, 'fake-grim');

writeFileSync(windowsFile, JSON.stringify([
  { id: 10, title: 'foot', app_id: 'foot', output: 'DP-1', width: 800, height: 600 },
]));
writeFileSync(outputsFile, JSON.stringify([
  { name: 'DP-1', x: 0, y: 0, width: 1280, height: 800 },
]));
writeFileSync(pngFile, PNG_1X1);
writeFileSync(stateFile, '{}');

writeFileSync(fakeViewport, [
  `#!${process.execPath}`,
  "const { appendFileSync, existsSync, readFileSync, writeFileSync } = require('node:fs');",
  "const args = process.argv.slice(2);",
  "appendFileSync(process.env.FAKE_VIEWPORT_LOG, `==call==\\n${args.join('\\n')}\\n`);",
  "const typeIndex = args.indexOf('-t');",
  "const type = typeIndex >= 0 ? args[typeIndex + 1] : '';",
  "const flag = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };",
  "if (type === 'view.query') {",
  "  process.stdout.write(JSON.stringify({ type: 'config', layout: 'builtin' }) + '\\n');",
  "  let windows = [];",
  "  try { windows = JSON.parse(readFileSync(process.env.FAKE_WINDOWS_FILE, 'utf8')); } catch {}",
  "  for (const w of windows) process.stdout.write(JSON.stringify({ type: 'view.added', replay: true, min_width: 0, min_height: 0, floating: false, minimized: false, content: 'none', xwayland: false, ...w }) + '\\n');",
  "  process.exit(0);",
  "}",
  "if (type === 'output.query') {",
  "  let outputs = [];",
  "  try { outputs = JSON.parse(readFileSync(process.env.FAKE_OUTPUTS_FILE, 'utf8')); } catch {}",
  "  process.stdout.write(JSON.stringify({ type: 'output.layout', outputs }) + '\\n');",
  "  process.exit(0);",
  "}",
  "const keysym = flag('--keysym');",
  "const pressed = flag('--pressed');",
  "if (process.env.FAKE_REFUSE_KEYSYM && keysym === process.env.FAKE_REFUSE_KEYSYM) {",
  "  process.stderr.write(`refused keysym ${keysym}\\n`);",
  "  process.exit(Number(process.env.FAKE_REFUSE_CODE || '3'));",
  "}",
  "if (process.env.FAKE_BLOCK_KEYSYM && keysym === process.env.FAKE_BLOCK_KEYSYM && pressed === 'false' && !existsSync(process.env.FAKE_BLOCK_FILE)) {",
  "  writeFileSync(process.env.FAKE_BLOCK_FILE, '1');",
  "  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 30000);",
  "  process.exit(0);",
  "}",
  "if (type === 'osk.key' || type === 'input.button') {",
  "  const field = type === 'osk.key' ? '--keysym' : '--button';",
  "  const id = flag(field);",
  "  const down = pressed === undefined || pressed === 'true';",
  "  const key = `${type === 'osk.key' ? 'key' : 'button'}:${id}`;",
  "  let state = {};",
  "  try { state = JSON.parse(readFileSync(process.env.FAKE_SEAT_STATE, 'utf8')); } catch {}",
  "  if (down) state[key] = true; else delete state[key];",
  "  writeFileSync(process.env.FAKE_SEAT_STATE, JSON.stringify(state));",
  "}",
  "process.exit(0);",
  '',
].join('\n'), { mode: 0o755 });

writeFileSync(fakeGrim, [
  `#!${process.execPath}`,
  "const { appendFileSync, readFileSync, writeFileSync } = require('node:fs');",
  "const args = process.argv.slice(2);",
  "appendFileSync(process.env.FAKE_GRIM_LOG, `==call==\\n${args.join('\\n')}\\n`);",
  "const output = args[args.length - 1];",
  "writeFileSync(output, readFileSync(process.env.FAKE_PNG_FILE));",
  "process.exit(0);",
  '',
].join('\n'), { mode: 0o755 });

const childEnv = {
  ...process.env,
  MCP_VIEWPORT_BIN: fakeViewport,
  MCP_VIEWPORT_GRIM: fakeGrim,
  MCP_VIEWPORT_SCREENSHOT_DIR: join(temp, 'shots'),
  MCP_VIEWPORT_LEASE_DIR: join(temp, 'leases'),
  MCP_VIEWPORT_TIMEOUT_MS: '5000',
  XDG_RUNTIME_DIR: join(temp, 'runtime'),
  FAKE_VIEWPORT_LOG: log,
  FAKE_GRIM_LOG: grimLog,
  FAKE_WINDOWS_FILE: windowsFile,
  FAKE_OUTPUTS_FILE: outputsFile,
  FAKE_PNG_FILE: pngFile,
  FAKE_SEAT_STATE: stateFile,
  FAKE_BLOCK_FILE: blockFile,
  FAKE_BLOCK_KEYSYM: '98',
  FAKE_REFUSE_KEYSYM: '113',
  FAKE_REFUSE_CODE: '3',
};
if (srcDir !== undefined) childEnv.MCP_VIEWPORT_SRC_DIR = srcDir;

const child = spawn(process.execPath, [server], {
  env: childEnv,
  stdio: ['pipe', 'pipe', 'pipe'],
});
let stderr = '';
child.stderr.setEncoding('utf8');
child.stderr.on('data', (chunk) => {
  stderr += chunk;
});

const pending = new Map();
let buffered = '';
child.stdout.setEncoding('utf8');
child.stdout.on('data', (chunk) => {
  buffered += chunk;
  let end;
  while ((end = buffered.indexOf('\n')) >= 0) {
    const line = buffered.slice(0, end);
    buffered = buffered.slice(end + 1);
    if (line.trim() === '') continue;
    const message = JSON.parse(line);
    const resolvePending = pending.get(message.id);
    if (resolvePending !== undefined) {
      pending.delete(message.id);
      resolvePending(message);
    }
  }
});

function parseCallLog(path) {
  if (!existsSync(path)) return [];
  const parts = readFileSync(path, 'utf8').split('==call==\n');
  parts.shift();
  return parts.map((part) => part.split('\n').filter((line) => line.length > 0));
}

function viewportCalls() {
  return parseCallLog(log);
}

function grimCalls() {
  return parseCallLog(grimLog);
}

function callsContain(messages) {
  return viewportCalls().some((args) => args.length === messages.length + 1
    && args[0] === 'msg'
    && messages.every((value, index) => args[index + 1] === value));
}

function seatState() {
  try {
    return JSON.parse(readFileSync(stateFile, 'utf8'));
  } catch {
    return {};
  }
}

function setWindows(windows) {
  writeFileSync(windowsFile, JSON.stringify(windows));
}

function setPng(buffer) {
  writeFileSync(pngFile, buffer);
}

async function waitFor(predicate, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return;
    await new Promise((done) => setTimeout(done, 25));
  }
  throw new Error('timed out waiting for condition');
}

let nextId = 1;
function rpcWithId(id, method, params = {}) {
  return new Promise((resolvePending, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`timed out waiting for ${method}\n${stderr}`));
    }, 10000);
    pending.set(id, (message) => {
      clearTimeout(timer);
      resolvePending(message);
    });
    child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', id, method, params })}\n`);
  });
}

function rpc(method, params = {}) {
  const id = nextId;
  nextId += 1;
  return rpcWithId(id, method, params);
}

function callRequest(arguments_) {
  const id = nextId;
  nextId += 1;
  return { id, promise: rpcWithId(id, 'tools/call', { name: 'viewport', arguments: arguments_ }) };
}

function call(arguments_) {
  return callRequest(arguments_).promise;
}

function notify(method, params = {}) {
  child.stdin.write(`${JSON.stringify({ jsonrpc: '2.0', method, params })}\n`);
}

function textOf(response) {
  assert.equal(response.result.isError, undefined, JSON.stringify(response.result));
  return response.result.content.find((block) => block.type === 'text').text;
}

function errorTextOf(response) {
  assert.equal(response.result.isError, true, JSON.stringify(response.result));
  return response.result.content.find((block) => block.type === 'text').text;
}

function verdictOf(text) {
  const lines = text.split('\n').map((line) => line.trim()).filter((line) => line.length > 0);
  for (let index = lines.length - 1; index >= 0; index -= 1) {
    if (!lines[index].startsWith('{')) continue;
    try {
      const parsed = JSON.parse(lines[index]);
      if (parsed !== null && typeof parsed === 'object' && typeof parsed.effect === 'string') return parsed;
    } catch {
      // Not the verdict line.
    }
  }
  throw new Error(`no verdict JSON in:\n${text}`);
}

try {
  const init = await rpc('initialize', {
    protocolVersion: '2025-06-18',
    capabilities: {},
    clientInfo: { name: 'test', version: '1' },
  });
  assert.equal(init.result.serverInfo.name, 'mcp-viewport');
  assert.equal(init.result.protocolVersion, '2025-06-18');
  assert.match(init.result.instructions, /screenshot first/i);
  notify('notifications/initialized');

  const list = await rpc('tools/list');
  assert.equal(list.result.tools.length, 1);
  assert.equal(list.result.tools[0].name, 'viewport');
  assert.deepEqual(list.result.tools[0].inputSchema.required, ['action']);

  // 1. Fused capture: image + indexed windows from one view.query, one result.
  const shot1 = await call({ action: 'screenshot' });
  const text1 = textOf(shot1);
  assert.match(text1, /screenshot of the whole Viewport desktop layout: 1x1 px PNG/);
  assert.match(text1, /#1 id=10 title="foot" app_id="foot" @ 800x600 \(size only; no x\/y yet\)/);
  const image1 = shot1.result.content.find((block) => block.type === 'image');
  assert.equal(image1.mimeType, 'image/png');
  assert.equal(Buffer.from(image1.data, 'base64').compare(PNG_1X1), 0);
  const verdict1 = verdictOf(text1);
  assert.equal(verdict1.effect, 'captured');
  assert.equal(verdict1.code, 'ok');
  assert.equal(verdict1.capture, 1);
  assert.equal(verdict1.windows, 1);
  assert.ok(callsContain(['-t', 'view.query']), 'fused capture did not run view.query');
  assert.equal(grimCalls().length, 1);

  // 2. Dedup on an identical frame: no image, fresh window indices, capture N.
  setWindows([
    { id: 11, title: 'editor', app_id: 'editor', output: 'DP-1', width: 900, height: 700 },
    { id: 12, title: 'term', app_id: 'foot', output: 'DP-1', width: 800, height: 600 },
  ]);
  const shot2 = await call({ action: 'screenshot' });
  const text2 = textOf(shot2);
  assert.match(text2, /frame unchanged since capture 1/);
  assert.match(text2, /#1 id=11 title="editor" app_id="editor"/);
  assert.match(text2, /#2 id=12 title="term" app_id="foot"/);
  assert.equal(shot2.result.content.find((block) => block.type === 'image'), undefined);
  const verdict2 = verdictOf(text2);
  assert.equal(verdict2.effect, 'unchanged');
  assert.equal(verdict2.code, 'dedup');
  assert.equal(verdict2.capture, 2);
  assert.equal(verdict2.since, 1);

  // 3. Downscale a frame whose long edge exceeds 1568 px, purely in Node.
  setPng(makePng(1600, 4));
  setWindows([{ id: 10, title: 'foot', app_id: 'foot', output: 'DP-1', width: 800, height: 600 }]);
  const shot3 = await call({ action: 'screenshot' });
  const text3 = textOf(shot3);
  assert.match(text3, /screenshot of the whole Viewport desktop layout: 1568x4 px PNG/);
  assert.match(text3, /downscaled from 1600x4/);
  const image3 = shot3.result.content.find((block) => block.type === 'image');
  const dims3 = pngDims(Buffer.from(image3.data, 'base64'));
  assert.deepEqual(dims3, { width: 1568, height: 4 });
  const verdict3 = verdictOf(text3);
  assert.equal(verdict3.downscaled, true);
  assert.equal(verdict3.capture, 3);

  // 4. Window addressing with size-only bounds falls back to output centre,
  //    reports approximate honestly, and queries output geometry once.
  const clickApprox = await call({ action: 'click', window: '#1' });
  const textApprox = textOf(clickApprox);
  assert.match(textApprox, /Clicked the left button at \(640, 400\)\./);
  assert.match(textApprox, /size-only rect/);
  assert.match(textApprox, /approximate/);
  const verdictApprox = verdictOf(textApprox);
  assert.equal(verdictApprox.effect, 'unverifiable');
  assert.equal(verdictApprox.code, 'injected');
  assert.equal(verdictApprox.window.index, 1);
  assert.equal(verdictApprox.window.id, 10);
  assert.equal(verdictApprox.window.approximate, true);
  assert.equal(verdictApprox.window.basis, 'output-centre');
  assert.ok(callsContain(['-t', 'output.query']), 'expected output.query for size-only fallback');
  assert.ok(callsContain(['-t', 'input.pointer', '--x', '640', '--y', '400']));
  assert.ok(callsContain(['-t', 'input.button', '--button', '272', '--pressed', 'true']));
  assert.ok(callsContain(['-t', 'input.button', '--button', '272', '--pressed', 'false']));
  assert.deepEqual(seatState(), {});

  // 5. Exact bounds: crop-to-window via grim -g, and exact centre clicks.
  setWindows([{ id: 11, title: 'editor', app_id: 'editor', output: 'DP-1', x: 100, y: 50, width: 400, height: 300 }]);
  setPng(makePng(2, 2));
  const crop = await call({ action: 'screenshot', window: '#1' });
  const cropText = textOf(crop);
  assert.match(cropText, /#1 id=11 title="editor" app_id="editor" @ 100,50 400x300/);
  const verdictCrop = verdictOf(cropText);
  assert.equal(verdictCrop.cropped, true);
  assert.equal(verdictCrop.code, 'cropped');
  assert.equal(verdictCrop.window.id, 11);
  assert.equal(verdictCrop.window.approximate, false);
  assert.ok(grimCalls().some((args) => {
    const index = args.indexOf('-g');
    return index >= 0 && args[index + 1] === '100,50 400x300';
  }), `grim was not called with -g crop geometry: ${JSON.stringify(grimCalls())}`);
  assert.ok(crop.result.content.find((block) => block.type === 'image'));

  const exactClick = await call({ action: 'click', window: 11 });
  const exactText = textOf(exactClick);
  assert.match(exactText, /Clicked the left button at \(300, 200\)\./);
  assert.doesNotMatch(exactText, / — approximate|used the centre of output/);
  const verdictExact = verdictOf(exactText);
  assert.equal(verdictExact.window.index, 1);
  assert.equal(verdictExact.window.id, 11);
  assert.equal(verdictExact.window.approximate, false);
  assert.equal(verdictExact.window.basis, 'window-bounds');
  assert.ok(callsContain(['-t', 'input.pointer', '--x', '300', '--y', '200']));

  // 6. Basic actions keep their human-readable lines and emit verdict JSON.
  const move = await call({ action: 'move', x: 10, y: 20 });
  assert.match(textOf(move), /Moved the pointer to \(10, 20\)/);
  assert.equal(verdictOf(textOf(move)).code, 'injected');
  assert.match(textOf(await call({ action: 'click', button: 'right' })), /Clicked the right button at the pointer/);
  assert.match(textOf(await call({ action: 'scroll', dx: -1, dy: 2 })), /Scrolled 2 notches up and 1 notch left/);
  const windowScroll = await call({ action: 'scroll', window: 1, dx: 0, dy: 1 });
  assert.match(textOf(windowScroll), /Scrolled 1 notch up at \(300, 200\)/);
  assert.equal(verdictOf(textOf(windowScroll)).window.id, 11);
  assert.match(textOf(await call({ action: 'type', text: 'Hi\n' })), /Typed 3 characters/);
  assert.match(textOf(await call({ action: 'key', key: 'ctrl+shift+t' })), /Pressed ctrl\+shift\+t/);
  const drag = await call({ action: 'drag', x: 10, y: 20, to_x: 30, to_y: 40 });
  assert.match(textOf(drag), /Dragged the left button from \(10, 20\) to \(30, 40\)/);
  assert.ok(callsContain(['-t', 'input.pointer', '--x', '10', '--y', '20']));
  assert.ok(callsContain(['-t', 'input.pointer', '--x', '30', '--y', '40']));
  assert.ok(callsContain(['-t', 'input.scroll', '--dx', '-1', '--dy', '2']));
  assert.ok(callsContain(['-t', 'osk.key', '--keysym', '65293', '--pressed', 'true']));
  assert.ok(callsContain(['-t', 'osk.key', '--keysym', '65507', '--pressed', 'true']));
  assert.deepEqual(seatState(), {});

  // 7. capture_after merges the verdict with after-state in one tool result.
  setWindows([{ id: 20, title: 'app', app_id: 'app', output: 'DP-1', width: 1280, height: 800 }]);
  const vpBeforeAfter = viewportCalls().length;
  const grimBeforeAfter = grimCalls().length;
  const afterUnchanged = await call({ action: 'click', x: 50, y: 60, capture_after: true });
  const afterText = textOf(afterUnchanged);
  assert.match(afterText, /Clicked the left button at \(50, 60\)\./);
  assert.match(afterText, /frame unchanged since capture 4/);
  assert.match(afterText, /#1 id=20 title="app" app_id="app"/);
  assert.equal(afterUnchanged.result.content.find((block) => block.type === 'image'), undefined);
  const verdictAfter = verdictOf(afterText);
  assert.equal(verdictAfter.effect, 'unverifiable');
  assert.equal(verdictAfter.code, 'injected');
  assert.deepEqual(verdictAfter.after, { capture: 5, changed: false, effect: 'unchanged', code: 'dedup' });
  const clickAfterViewportSpawns = viewportCalls().length - vpBeforeAfter;
  const clickAfterGrimSpawns = grimCalls().length - grimBeforeAfter;
  assert.equal(clickAfterViewportSpawns, 4);
  assert.equal(clickAfterGrimSpawns, 1);
  process.stderr.write(`mcp-viewport: click(x,y)+capture_after spawns: viewport-msg=${clickAfterViewportSpawns}, grim=${clickAfterGrimSpawns}, tool-results=1\n`);

  setPng(makePng(3, 2));
  setWindows([{ id: 21, title: 'app2', app_id: 'app2', output: 'DP-1', width: 1280, height: 800 }]);
  const afterChanged = await call({ action: 'click', x: 70, y: 80, capture_after: true });
  const changedText = textOf(afterChanged);
  assert.match(changedText, /Clicked the left button at \(70, 80\)\./);
  assert.match(changedText, /screenshot of the whole Viewport desktop layout: 3x2 px PNG/);
  assert.match(changedText, /#1 id=21 title="app2" app_id="app2"/);
  assert.ok(afterChanged.result.content.find((block) => block.type === 'image'));
  const verdictChanged = verdictOf(changedText);
  assert.deepEqual(verdictChanged.after, { capture: 6, changed: true, effect: 'captured', code: 'ok' });

  // 8. Refusal: structured verdict carries the client's exit code, and a
  //    refused action never runs capture_after.
  const queriesBeforeRefuse = viewportCalls().filter((args) => args.includes('view.query')).length;
  const vpBeforeRefuse = viewportCalls().length;
  const refused = await call({ action: 'key', key: 'q', capture_after: true });
  const refusedText = errorTextOf(refused);
  assert.match(refusedText, /refused keysym 113/);
  const verdictRefused = verdictOf(refusedText);
  assert.equal(verdictRefused.effect, 'refused');
  assert.equal(verdictRefused.code, 3);
  assert.equal(verdictRefused.window, null);
  assert.equal(refused.result.content.find((block) => block.type === 'image'), undefined);
  assert.equal(viewportCalls().length - vpBeforeRefuse, 1);
  assert.equal(viewportCalls().filter((args) => args.includes('view.query')).length, queriesBeforeRefuse);

  // A refusal mid-batch compensates the keys the accepted prefix held.
  const midBatch = await call({ action: 'type', text: 'Q' });
  const midText = errorTextOf(midBatch);
  assert.match(midText, /Released shift/);
  const verdictMid = verdictOf(midText);
  assert.equal(verdictMid.effect, 'refused');
  assert.equal(verdictMid.code, 3);
  assert.deepEqual(seatState(), {}, 'compensation left a key held after a refused batch');

  // 9. Aborting an in-flight batch kills it, releases what was held, and the
  //    release action finds the ledger clean.
  assert.equal(existsSync(blockFile), false);
  const pendingCall = callRequest({ action: 'type', text: 'b' });
  await waitFor(() => viewportCalls().some((args) => args.includes('--keysym') && args.includes('98') && args.includes('false')));
  assert.equal(seatState()['key:98'], true, 'expected the press to be applied before the hung release');
  notify('notifications/cancelled', { requestId: pendingCall.id });
  const abortedResponse = await pendingCall.promise;
  const abortText = errorTextOf(abortedResponse);
  assert.match(abortText, /tool call aborted/);
  const verdictAbort = verdictOf(abortText);
  assert.equal(verdictAbort.effect, 'aborted');
  assert.equal(verdictAbort.code, 'aborted');
  assert.deepEqual(seatState(), {}, 'aborted batch left a key held');
  assert.ok(viewportCalls().filter((args) => args.includes('98') && args.includes('false')).length >= 2,
    'expected a compensation release after the aborted batch');

  const release = await call({ action: 'release' });
  const releaseText = textOf(release);
  assert.match(releaseText, /Nothing was known to be held/);
  const verdictRelease = verdictOf(releaseText);
  assert.equal(verdictRelease.effect, 'unverifiable');
  assert.equal(verdictRelease.code, 'released');
  assert.deepEqual(seatState(), {});

  const bad = await call({ action: 'move', x: 10 });
  const badText = errorTextOf(bad);
  assert.match(badText, /move needs both x and y/);
  assert.equal(verdictOf(badText).effect, 'refused');

  process.stderr.write('mcp-viewport: all checks passed\n');
} finally {
  child.kill();
  rmSync(temp, { recursive: true, force: true });
}
