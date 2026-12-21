/**
 * MCP stdio server for computer use on a live Viewport session.
 *
 * This is the transport half of @codebam/dsh-tool-viewport: the message,
 * keystroke and rendering modules are the pinned plugin's own, so dsh and
 * every other harness drive the seat through exactly the same vocabulary.
 * What differs is the result shape -- MCP carries screenshots as base64 image
 * content instead of dsh's attachment store -- and the fused capture and
 * element-ish window addressing this transport adds on top of the same
 * control-message vocabulary.
 *
 * Only JSON-RPC goes to stdout; diagnostics, if any, go to stderr.
 */
import { execFile, spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { readdirSync } from 'node:fs';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createInterface } from 'node:readline';
import { deflateSync, inflateSync } from 'node:zlib';

// The installed package copies the pinned plugin's src/ beside this file;
// a checkout without it (running this test straight from the repository) may
// point MCP_VIEWPORT_SRC_DIR at the pin instead of duplicating its modules.
function srcUrl(name) {
  const override = process.env.MCP_VIEWPORT_SRC_DIR;
  if (override !== undefined && override.length > 0) {
    return pathToFileURL(join(override, name)).href;
  }
  return new URL(`./src/${name}`, import.meta.url).href;
}

const { BUTTON_CODES, buttonMessage, pointerMessage, scrollMessage } = await import(srcUrl('messages.mjs'));
const { canonicalChord, chordMessages, typeText } = await import(srcUrl('keys.mjs'));
const { releaseSummary, screenshotSummary, scrollPhrase, typeSummary } = await import(srcUrl('render.mjs'));
const {
  describeInputs,
  heldAfter,
  inputKey,
  inputStateChange,
  pressedInputs,
  releaseMessage,
  releasePlan,
} = await import(srcUrl('held.mjs'));
const { acquireLease, DEFAULT_LEASE_WAIT_MS, resolveLeaseTarget } = await import(srcUrl('lease.mjs'));

const SERVER_NAME = 'mcp-viewport';
const SERVER_VERSION = '0.1.0';
const PROTOCOL_VERSION = '2025-06-18';

const ACTIONS = ['screenshot', 'move', 'click', 'scroll', 'drag', 'type', 'key', 'release'];
const MAX_TYPE_LENGTH = 2000;
const MAX_OUTPUT = 16 * 1024 * 1024;
const COMPENSATION_CAP_MS = 2000;
const DEFAULT_MAX_IMAGE_EDGE = 1568;

function positiveInt(value, fallback) {
  if (value === undefined) return fallback;
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed > 0 ? Math.floor(parsed) : fallback;
}

function nonNegativeInt(value, fallback) {
  if (value === undefined) return fallback;
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed >= 0 ? Math.floor(parsed) : fallback;
}

const config = {
  // The control socket only trusts the binary the session runs, so the
  // launcher pins the live system path rather than a different store build.
  executable: process.env.MCP_VIEWPORT_BIN || '/run/current-system/sw/bin/viewport',
  socket: process.env.MCP_VIEWPORT_SOCKET,
  grim: process.env.MCP_VIEWPORT_GRIM || 'grim',
  screenshotDir: process.env.MCP_VIEWPORT_SCREENSHOT_DIR || join(tmpdir(), 'mcp-viewport'),
  timeoutMs: positiveInt(process.env.MCP_VIEWPORT_TIMEOUT_MS, 10000),
  maxImageEdge: positiveInt(process.env.MCP_VIEWPORT_MAX_EDGE, DEFAULT_MAX_IMAGE_EDGE),
  leaseDir: process.env.MCP_VIEWPORT_LEASE_DIR,
  leaseWaitMs: nonNegativeInt(process.env.MCP_VIEWPORT_LEASE_WAIT_MS, DEFAULT_LEASE_WAIT_MS),
};

/**
 * Environment for the two clients. Harnesses launched from a service have no
 * Wayland variables, but the compositor's socket name carries the display it
 * listens on; recovering it here keeps the fix inside this MCP process rather
 * than changing every harness wrapper's environment.
 */
function childEnv() {
  const env = { ...process.env };
  if (!env.XDG_RUNTIME_DIR && typeof process.getuid === 'function') {
    env.XDG_RUNTIME_DIR = `/run/user/${process.getuid()}`;
  }
  if (!env.WAYLAND_DISPLAY && env.XDG_RUNTIME_DIR) {
    try {
      const sockets = readdirSync(env.XDG_RUNTIME_DIR)
        .filter((name) => /^viewport-wayland-.+\.sock$/.test(name))
        .sort();
      if (sockets.length > 0) {
        env.WAYLAND_DISPLAY = sockets[0].slice('viewport-'.length, -'.sock'.length);
      }
    } catch {
      // No runtime dir yet: the client reports the missing session itself.
    }
  }
  return env;
}

function exec(command, args, options) {
  return new Promise((resolve, reject) => {
    execFile(command, args, options, (error, stdout, stderr) => {
      if (error !== null) {
        error.stdout = stdout;
        error.stderr = stderr;
        reject(error);
        return;
      }
      resolve({ stdout, stderr });
    });
  });
}

function shellQuote(value) {
  return `'${value.replaceAll("'", "'\\''")}'`;
}

/**
 * The script that runs a batch: a `run` helper that numbers each invocation,
 * stops at the first refusal with the invocation's own exit code and the
 * failing message's place in the batch on stderr, and otherwise records the
 * completed message's number in `$VIEWPORT_PROGRESS` when the seat asked for
 * a progress marker.
 */
function batchScript(command, messages) {
  const lines = [
    'n=0',
    'run() {',
    '  n=$((n + 1))',
    `  ${command.join(' ')} "$@" || { s=$?; echo "viewport: message $n of ${messages.length} was refused (exit $s)" >&2; exit $s; }`,
    '  [ -z "${VIEWPORT_PROGRESS:-}" ] || printf \'%s\\n\' "$n" >> "$VIEWPORT_PROGRESS" 2>/dev/null || true',
    '}',
    ...messages.map((message) => `run ${message.map(shellQuote).join(' ')}`),
  ];
  return `${lines.join('\n')}\n`;
}

function aborted() {
  const error = new Error('tool call aborted');
  error.name = 'AbortError';
  return error;
}

function refusalIndex(stderr) {
  if (typeof stderr !== 'string') return undefined;
  const match = /message (\d+) of \d+ was refused/.exec(stderr);
  if (match === null) return undefined;
  const index = Number(match[1]);
  return Number.isInteger(index) && index >= 1 ? index : undefined;
}

function childFailure(kind, { code, signal, message, stdout = '', stderr = '' } = {}) {
  const error = new Error(message ?? `the ${kind} failed`);
  error.kind = kind;
  if (code !== undefined) error.code = code;
  if (signal !== undefined) error.signal = signal;
  error.stdout = stdout;
  error.stderr = stderr;
  error.killed = kind === 'timeout' || kind === 'abort' || kind === 'output';
  return error;
}

/**
 * Run one command in its own process group, collecting its output. A timeout
 * or abort kills the whole group so a `viewport msg` grandchild cannot
 * outlive the call and press something after compensation has run.
 */
function runChild(command, args, { timeout, signal, env }) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, {
      detached: true,
      stdio: ['ignore', 'pipe', 'pipe'],
      env,
    });
    let stdout = '';
    let stderr = '';
    let kind;
    let settled = false;
    let timer;

    const finish = (error, value) => {
      if (settled) return;
      settled = true;
      if (timer !== undefined) clearTimeout(timer);
      signal?.removeEventListener('abort', onAbort);
      if (error === undefined) resolve(value);
      else reject(error);
    };
    const killGroup = () => {
      if (child.pid === undefined) return;
      try {
        process.kill(-child.pid, 'SIGKILL');
      } catch {
        try {
          child.kill('SIGKILL');
        } catch {
          // Nothing left to kill either way.
        }
      }
    };
    const fail = (nextKind) => {
      if (settled || kind !== undefined) return;
      kind = nextKind;
      killGroup();
    };
    const onAbort = () => fail('abort');
    const onTimer = () => fail('timeout');

    if (signal !== undefined) {
      signal.addEventListener('abort', onAbort, { once: true });
      if (signal.aborted) onAbort();
    }
    if (Number.isFinite(timeout) && timeout > 0) timer = setTimeout(onTimer, timeout);

    child.stdout.setEncoding('utf8');
    child.stderr.setEncoding('utf8');
    child.stdout.on('data', (chunk) => {
      stdout += chunk;
      if (stdout.length + stderr.length > MAX_OUTPUT) fail('output');
    });
    child.stderr.on('data', (chunk) => {
      stderr += chunk;
      if (stdout.length + stderr.length > MAX_OUTPUT) fail('output');
    });
    child.on('error', (error) => {
      finish(childFailure(kind ?? 'spawn', { code: error.code, message: error.message, stdout, stderr }));
    });
    child.on('close', (code, closedBy) => {
      if (settled) return;
      if (kind === 'abort') {
        finish(childFailure('abort', { code, signal: closedBy, stdout, stderr }));
        return;
      }
      if (kind === 'timeout') {
        finish(childFailure('timeout', { code, signal: closedBy, stdout, stderr }));
        return;
      }
      if (kind === 'output') {
        finish(childFailure('output', { code, signal: closedBy, stdout, stderr }));
        return;
      }
      if (code === 0) {
        finish(undefined, { stdout, stderr });
        return;
      }
      finish(childFailure('exit', { code, signal: closedBy, stdout, stderr }));
    });
  });
}

function compensationSentence({ released, failed }) {
  if (released.length === 0 && failed.length === 0) {
    return 'Nothing was held, so nothing was released.';
  }
  const failedInputs = failed.map((entry) => entry.input);
  const failedNames = describeInputs(failedInputs);
  if (failed.length === 0) {
    return `Released ${describeInputs(released)} (reverse press order); nothing is left held.`;
  }
  const reason = failed[0].reason;
  const stillHeld = failed.length === 1 ? 'it may still be held' : 'they may still be held';
  if (released.length === 0) {
    return `Could not release ${failedNames} (${reason}); ${stillHeld} — call the \`release\` action.`;
  }
  return `Released ${describeInputs(released)} (reverse press order); could not release ${failedNames} (${reason}); ${stillHeld} — call the \`release\` action.`;
}

/**
 * A serialized seat for one Viewport session. Every run and release goes
 * through one FIFO, takes a per-socket cross-process lease while it runs, and
 * compensates a batch that stopped part-way by releasing the keys and buttons
 * its prefix had pressed.
 */
class Seat {
  #base;

  #socket;

  #leaseDir;

  #leaseWaitMs;

  #leaseTarget;

  #jobs = [];

  #busy = false;

  #ledger = new Map();

  constructor(socket) {
    this.#socket = socket;
    this.#base = socket === undefined ? ['msg'] : ['msg', '--socket', socket];
    this.#leaseDir = config.leaseDir;
    this.#leaseWaitMs = config.leaseWaitMs;
  }

  timeoutFor(count) {
    if (count <= 1) return config.timeoutMs;
    return Math.max(config.timeoutMs, Math.min(count * 500 + 3000, 300_000));
  }

  async run(messages, signal) {
    if (messages.length === 0) return;
    if (signal?.aborted) throw aborted();
    await this.#enqueue(() => this.#runBatch(messages, signal), signal);
  }

  /**
   * Run a read-only query (view.query, output.query) through the same FIFO,
   * returning its stdout. Queries hold no ledger state and take no lease.
   */
  async query(args, signal) {
    if (signal?.aborted) throw aborted();
    return this.#enqueue(async () => {
      try {
        const { stdout } = await this.#invoke(args, signal, config.timeoutMs);
        return stdout;
      } catch (failure) {
        if (failure?.noProcess === true || failure?.kind === 'abort') throw aborted();
        throw this.#shape(failure, config.timeoutMs);
      }
    }, signal);
  }

  async releaseAll(signal) {
    if (signal?.aborted) throw aborted();
    return this.#enqueue(() => this.#releaseNow(signal), signal);
  }

  #enqueue(task, signal) {
    return new Promise((resolve, reject) => {
      const job = { task, signal, resolve, reject, started: false, settled: false, cancelled: false, onAbort: undefined };
      if (signal !== undefined) {
        job.onAbort = () => {
          if (job.started || job.settled) return;
          job.cancelled = true;
          const index = this.#jobs.indexOf(job);
          if (index !== -1) this.#jobs.splice(index, 1);
          this.#settle(job, () => reject(aborted()));
        };
        signal.addEventListener('abort', job.onAbort, { once: true });
      }
      this.#jobs.push(job);
      this.#pump();
    });
  }

  #settle(job, action) {
    if (job.settled) return;
    job.settled = true;
    if (job.onAbort !== undefined) job.signal.removeEventListener('abort', job.onAbort);
    action();
  }

  #pump() {
    if (this.#busy) return;
    this.#busy = true;
    void this.#drain();
  }

  async #drain() {
    try {
      while (this.#jobs.length > 0) {
        const job = this.#jobs.shift();
        if (job.cancelled || job.settled) continue;
        if (job.signal?.aborted) {
          this.#settle(job, () => job.reject(aborted()));
          continue;
        }
        job.started = true;
        if (job.onAbort !== undefined) {
          job.signal.removeEventListener('abort', job.onAbort);
          job.onAbort = undefined;
        }
        try {
          const value = await job.task();
          this.#settle(job, () => job.resolve(value));
        } catch (error) {
          this.#settle(job, () => job.reject(error));
        }
      }
    } finally {
      this.#busy = false;
    }
  }

  #environment(extra) {
    const env = childEnv();
    if (extra === undefined) return env;
    return { ...env, ...extra };
  }

  #compensationTimeout() {
    return Math.max(1, Math.min(config.timeoutMs, COMPENSATION_CAP_MS));
  }

  #lease() {
    if (this.#leaseTarget === undefined) {
      const env = childEnv();
      this.#leaseTarget = resolveLeaseTarget({
        socket: this.#socket,
        runtimeDir: env.XDG_RUNTIME_DIR,
        waylandDisplay: env.WAYLAND_DISPLAY,
        leaseDir: this.#leaseDir,
        env,
      }).catch((error) => {
        this.#leaseTarget = undefined;
        throw error;
      });
    }
    return this.#leaseTarget;
  }

  async #takeLease(signal) {
    try {
      return await acquireLease(await this.#lease(), { signal, waitMs: this.#leaseWaitMs });
    } catch (error) {
      if (error?.name === 'AbortError') throw aborted();
      throw error;
    }
  }

  async #invoke(message, signal, timeout, extraEnv) {
    if (signal?.aborted) {
      const error = aborted();
      error.noProcess = true;
      throw error;
    }
    return runChild(config.executable, [...this.#base, ...message], {
      timeout,
      signal,
      env: this.#environment(extraEnv),
    });
  }

  async #invokeScript(messages, signal, timeout, progressPath) {
    if (signal?.aborted) {
      const error = aborted();
      error.noProcess = true;
      throw error;
    }
    const command = [config.executable, ...this.#base].map(shellQuote);
    return runChild('sh', ['-c', batchScript(command, messages)], {
      timeout,
      signal,
      env: this.#environment(progressPath === undefined ? undefined : { VIEWPORT_PROGRESS: progressPath }),
    });
  }

  async #progressFile() {
    let dir;
    try {
      dir = await mkdtemp(join(tmpdir(), 'mcp-viewport-run-'));
      const path = join(dir, 'progress');
      await writeFile(path, '');
      return {
        path,
        cleanup: async () => {
          try {
            await rm(dir, { recursive: true, force: true });
          } catch {
            // A leftover temp directory must never mask the batch's error.
          }
        },
      };
    } catch {
      if (dir !== undefined) {
        try {
          await rm(dir, { recursive: true, force: true });
        } catch {
          // Best effort; the marker is an optimisation, not a correctness need.
        }
      }
      return undefined;
    }
  }

  async #invokeBatch(messages, signal, timeout) {
    if (messages.length === 1) {
      await this.#invoke(messages[0], signal, timeout);
      return;
    }
    const progress = await this.#progressFile();
    try {
      await this.#invokeScript(messages, signal, timeout, progress?.path);
    } catch (error) {
      if (progress !== undefined) error.completed = await readProgress(progress.path);
      throw error;
    } finally {
      await progress?.cleanup();
    }
  }

  #heldForFailure(messages, failure) {
    let refused = refusalIndex(failure.stderr);
    if (refused === undefined && failure.kind === 'exit') refused = 1;
    if (refused !== undefined) {
      const count = Math.min(refused - 1, messages.length);
      return { held: heldAfter(messages.slice(0, count)), prefix: messages.slice(0, count) };
    }
    if (failure.completed !== undefined) {
      const count = Math.min(Math.max(failure.completed, 0), messages.length);
      const prefix = messages.slice(0, count);
      const held = heldAfter(prefix);
      const next = messages[count];
      const change = next === undefined ? undefined : inputStateChange(next);
      if (change !== undefined && change.pressed) {
        const key = inputKey(change.input);
        const rest = held.filter((input) => inputKey(input) !== key);
        rest.push(change.input);
        return { held: rest, prefix };
      }
      return { held, prefix };
    }
    return { held: pressedInputs(messages), prefix: [] };
  }

  async #compensate(held) {
    const released = [];
    const failed = [];
    for (const input of [...held].reverse()) {
      try {
        await this.#invoke(releaseMessage(input), undefined, this.#compensationTimeout());
        released.push(input);
        this.#ledger.delete(inputKey(input));
      } catch (error) {
        failed.push({ input, reason: this.#reason(error) });
      }
    }
    return { released, failed };
  }

  #reason(error) {
    if (error?.kind === 'spawn') {
      return error.code === 'ENOENT' ? 'the viewport client is not on this machine' : 'the viewport client could not start';
    }
    if (error?.kind === 'timeout') return `no answer within ${this.#compensationTimeout()}ms`;
    if (error?.kind === 'output') return 'too much output';
    const stderr = typeof error?.stderr === 'string' ? error.stderr.trim() : '';
    if (stderr.length > 0) return stderr.split('\n')[0];
    return error?.message ?? 'unknown failure';
  }

  #remember(input) {
    const key = inputKey(input);
    this.#ledger.delete(key);
    this.#ledger.set(key, input);
  }

  #applyMessages(messages) {
    for (const message of messages) {
      const change = inputStateChange(message);
      if (change === undefined) continue;
      if (change.pressed) this.#remember(change.input);
      else this.#ledger.delete(inputKey(change.input));
    }
  }

  async #runBatch(messages, signal) {
    if (signal?.aborted) throw aborted();
    const lease = await this.#takeLease(signal);
    try {
      const timeout = this.timeoutFor(messages.length);
      try {
        await this.#invokeBatch(messages, signal, timeout);
      } catch (failure) {
        if (failure?.kind === undefined || failure?.noProcess === true) throw failure;
        if (failure.kind === 'spawn') throw this.#shape(failure, timeout);
        const { held, prefix } = this.#heldForFailure(messages, failure);
        this.#applyMessages(prefix);
        for (const input of held) this.#remember(input);
        const report = await this.#compensate(held);
        const error = this.#shape(failure, timeout);
        error.message = `${error.message} ${compensationSentence(report)}`;
        throw error;
      }
      this.#applyMessages(messages);
    } finally {
      await lease.release();
    }
  }

  async #releaseNow(signal) {
    const lease = await this.#takeLease(signal);
    try {
      const known = [...this.#ledger.values()];
      const released = [];
      const failed = [];
      for (const input of releasePlan(known)) {
        if (signal?.aborted) throw aborted();
        try {
          await this.#invoke(releaseMessage(input), signal, config.timeoutMs);
          released.push(input);
          this.#ledger.delete(inputKey(input));
        } catch (error) {
          if (error?.noProcess === true || error?.kind === 'abort') throw aborted();
          failed.push({ input, reason: this.#reason(error) });
        }
      }
      return { known, released, failed };
    } finally {
      await lease.release();
    }
  }

  #shape(failure, timeout) {
    let error;
    if (failure.kind === 'abort') {
      error = aborted();
    } else if (failure.kind === 'timeout') {
      error = new Error(`\`${config.executable}\` did not answer within ${timeout}ms; is a Viewport session running?`);
      error.effect = 'unverifiable';
      error.code = 'timeout';
    } else if (failure.kind === 'output') {
      error = new Error(`\`${config.executable}\` produced more than 16 MiB of output; the batch was stopped`);
      error.effect = 'unverifiable';
      error.code = 'output_limit';
    } else if (failure.kind === 'spawn') {
      if (failure.code === 'ENOENT') {
        error = new Error(`cannot run \`${config.executable}\`: ${failure.message} — MCP_VIEWPORT_BIN/MCP_VIEWPORT_GRIM must name the Viewport and grim clients`);
        error.effect = 'unavailable';
        error.code = 'client_missing';
      } else {
        error = new Error(`cannot run \`${config.executable}\`: ${failure.message ?? failure.code ?? 'the client did not start'}`);
        error.effect = 'unavailable';
        error.code = 'spawn_failed';
      }
    } else {
      const stderr = typeof failure.stderr === 'string' ? failure.stderr.trim() : '';
      error = new Error(stderr.length > 0 ? stderr : `\`${config.executable}\` exited ${failure.code ?? 'unnamed'} with no message on stderr`);
      error.effect = 'refused';
      error.exitCode = failure.code;
      error.code = failure.code ?? 'refused';
    }
    return error;
  }
}

async function readProgress(path) {
  try {
    const text = await readFile(path, 'utf8');
    const lines = text.split('\n').filter((line) => line.trim().length > 0);
    if (lines.length === 0) return 0;
    const value = Number(lines[lines.length - 1]);
    return Number.isInteger(value) && value >= 0 ? value : undefined;
  } catch {
    return undefined;
  }
}

function shapeExec(error, executable, timeout, hint) {
  if (error.name === 'AbortError') return aborted();
  if (error.code === 'ENOENT') {
    const wrapped = new Error(`cannot run \`${executable}\`: ${error.message}${hint === undefined ? '' : ` — ${hint}`}`);
    wrapped.effect = 'unavailable';
    wrapped.code = 'client_missing';
    return wrapped;
  }
  if (error.killed) {
    const wrapped = new Error(`\`${executable}\` did not answer within ${timeout}ms; is a Viewport session running?`);
    wrapped.effect = 'unverifiable';
    wrapped.code = 'timeout';
    return wrapped;
  }
  const stderr = typeof error.stderr === 'string' ? error.stderr.trim() : '';
  const wrapped = new Error(stderr.length > 0 ? stderr : `\`${executable}\` exited ${error.code ?? 'unnamed'} with no message on stderr`);
  wrapped.effect = 'refused';
  wrapped.exitCode = error.code;
  wrapped.code = error.code ?? 'refused';
  return wrapped;
}

function shotName(now = new Date()) {
  const pad = (value, width = 2) => String(value).padStart(width, '0');
  const stamp = [
    now.getFullYear(), pad(now.getMonth() + 1), pad(now.getDate()), '-',
    pad(now.getHours()), pad(now.getMinutes()), pad(now.getSeconds()), pad(now.getMilliseconds(), 3),
  ].join('');
  return `viewport-${stamp}-${Math.random().toString(36).slice(2, 6)}.png`;
}

const PNG_SIGNATURE = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);

function pngSize(data) {
  const png = Buffer.isBuffer(data) ? data : Buffer.from(data);
  if (png.length < 24 || !png.subarray(0, 8).equals(PNG_SIGNATURE) || png.subarray(12, 16).toString('latin1') !== 'IHDR') {
    throw new Error('the capture is not a PNG — grim did not write an image');
  }
  return { width: png.readUInt32BE(16), height: png.readUInt32BE(20) };
}

const PNG_CHANNELS = { 0: 1, 2: 3, 4: 2, 6: 4 };

/**
 * Decode the 8-bit non-interlaced PNG grim writes. This is not a general
 * decoder: it covers the colour types grim emits so downscaling needs no
 * ImageMagick in the closure.
 */
function decodePng(data) {
  const png = Buffer.isBuffer(data) ? data : Buffer.from(data);
  if (png.length < 33 || !png.subarray(0, 8).equals(PNG_SIGNATURE)) {
    throw new Error('not a PNG');
  }
  let offset = 8;
  let header;
  const idat = [];
  while (offset + 8 <= png.length) {
    const length = png.readUInt32BE(offset);
    const type = png.subarray(offset + 4, offset + 8).toString('latin1');
    const start = offset + 8;
    const end = start + length;
    if (end + 4 > png.length) throw new Error('truncated PNG chunk');
    const chunk = png.subarray(start, end);
    if (type === 'IHDR') {
      header = {
        width: chunk.readUInt32BE(0),
        height: chunk.readUInt32BE(4),
        bitDepth: chunk[8],
        colorType: chunk[9],
        compression: chunk[10],
        filter: chunk[11],
        interlace: chunk[12],
      };
    } else if (type === 'IDAT') {
      idat.push(chunk);
    } else if (type === 'IEND') {
      break;
    }
    offset = end + 4;
  }
  if (header === undefined) throw new Error('PNG has no IHDR');
  const channels = PNG_CHANNELS[header.colorType];
  if (header.bitDepth !== 8 || header.interlace !== 0 || channels === undefined || header.compression !== 0 || header.filter !== 0) {
    throw new Error(`unsupported PNG for downscale (bit depth ${header.bitDepth}, colour type ${header.colorType}, interlace ${header.interlace})`);
  }
  const raw = inflateSync(Buffer.concat(idat));
  const stride = header.width * channels;
  if (raw.length < (stride + 1) * header.height) throw new Error('truncated PNG image data');
  const out = Buffer.alloc(stride * header.height);
  let prev = Buffer.alloc(stride);
  for (let y = 0; y < header.height; y += 1) {
    const filter = raw[y * (stride + 1)];
    const rowStart = y * (stride + 1) + 1;
    const row = raw.subarray(rowStart, rowStart + stride);
    const cur = out.subarray(y * stride, (y + 1) * stride);
    for (let x = 0; x < stride; x += 1) {
      const left = x >= channels ? cur[x - channels] : 0;
      const up = prev[x];
      const upperLeft = x >= channels ? prev[x - channels] : 0;
      let value;
      switch (filter) {
        case 0:
          value = row[x];
          break;
        case 1:
          value = row[x] + left;
          break;
        case 2:
          value = row[x] + up;
          break;
        case 3:
          value = row[x] + ((left + up) >> 1);
          break;
        case 4: {
          const p = left + up - upperLeft;
          const pa = Math.abs(p - left);
          const pb = Math.abs(p - up);
          const pc = Math.abs(p - upperLeft);
          const predictor = pa <= pb && pa <= pc ? left : (pb <= pc ? up : upperLeft);
          value = row[x] + predictor;
          break;
        }
        default:
          throw new Error(`unknown PNG filter ${filter}`);
      }
      cur[x] = value & 0xff;
    }
    prev = cur;
  }
  return { width: header.width, height: header.height, channels, colorType: header.colorType, data: out };
}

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

function encodePng({ width, height, channels, colorType, data }) {
  const header = Buffer.alloc(13);
  header.writeUInt32BE(width, 0);
  header.writeUInt32BE(height, 4);
  header[8] = 8;
  header[9] = colorType;
  header[10] = 0;
  header[11] = 0;
  header[12] = 0;
  const stride = width * channels;
  const raw = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y += 1) {
    raw[y * (stride + 1)] = 0;
    data.copy(raw, y * (stride + 1) + 1, y * stride, (y + 1) * stride);
  }
  const idat = deflateSync(raw);
  return Buffer.concat([
    PNG_SIGNATURE,
    pngChunk('IHDR', header),
    pngChunk('IDAT', idat),
    pngChunk('IEND', Buffer.alloc(0)),
  ]);
}

/** Area-average downscale so text stays legible on the shrunk copy. */
function resizePng(image, maxEdge) {
  const { width, height, channels, colorType, data } = image;
  const longEdge = Math.max(width, height);
  if (longEdge <= maxEdge) return { scaled: false, width, height, data: null };
  const scale = maxEdge / longEdge;
  const newWidth = Math.max(1, Math.round(width * scale));
  const newHeight = Math.max(1, Math.round(height * scale));
  const out = Buffer.alloc(newWidth * newHeight * channels);
  const xRanges = [];
  for (let x = 0; x < newWidth; x += 1) {
    const x0 = Math.floor((x * width) / newWidth);
    const x1 = Math.max(x0 + 1, Math.floor(((x + 1) * width) / newWidth));
    xRanges.push([x0, Math.min(width, x1)]);
  }
  for (let y = 0; y < newHeight; y += 1) {
    const y0 = Math.floor((y * height) / newHeight);
    const y1 = Math.min(height, Math.max(y0 + 1, Math.floor(((y + 1) * height) / newHeight)));
    const sums = new Uint32Array(newWidth * channels);
    const counts = new Uint32Array(newWidth);
    for (let sy = y0; sy < y1; sy += 1) {
      const rowStart = sy * width * channels;
      for (let x = 0; x < newWidth; x += 1) {
        const [x0, x1] = xRanges[x];
        const count = x1 - x0;
        for (let sx = x0; sx < x1; sx += 1) {
          const source = rowStart + sx * channels;
          const target = x * channels;
          for (let c = 0; c < channels; c += 1) sums[target + c] += data[source + c];
        }
        counts[x] += count;
      }
    }
    const rowStart = y * newWidth * channels;
    for (let x = 0; x < newWidth; x += 1) {
      const count = counts[x] || 1;
      for (let c = 0; c < channels; c += 1) {
        out[rowStart + x * channels + c] = Math.round(sums[x * channels + c] / count);
      }
    }
  }
  return {
    scaled: true,
    width: newWidth,
    height: newHeight,
    data: encodePng({ width: newWidth, height: newHeight, channels, colorType, data: out }),
  };
}

async function capture(signal, geometry) {
  await mkdir(config.screenshotDir, { recursive: true });
  const path = join(config.screenshotDir, shotName());
  const args = geometry === undefined ? [path] : ['-g', geometry, path];
  try {
    await exec(config.grim, args, {
      timeout: config.timeoutMs,
      signal,
      env: childEnv(),
      maxBuffer: MAX_OUTPUT,
      encoding: 'utf8',
    });
  } catch (error) {
    throw shapeExec(error, config.grim, config.timeoutMs, 'MCP_VIEWPORT_BIN/MCP_VIEWPORT_GRIM must name the Viewport and grim clients');
  }
  const data = await readFile(path);
  const { width, height } = pngSize(data);
  return { path, data, width, height };
}

function parseJsonLines(stdout) {
  const events = [];
  for (const line of String(stdout).split('\n')) {
    const trimmed = line.trim();
    if (trimmed.length === 0) continue;
    try {
      const value = JSON.parse(trimmed);
      if (value !== null && typeof value === 'object') events.push(value);
    } catch {
      // Ignore non-JSON chatter; the query's own events are the JSON lines.
    }
  }
  return events;
}

// Last observed state. Bounds are kept from the last view.query so window
// addressing needs no extra round trip; capture hashes drive frame dedup.
let lastWindows = null;
let lastOutputs = null;
let lastCaptureHash = null;
let lastChangedSeq = 0;
let captureSeq = 0;

async function queryWindows(signal) {
  const stdout = await seat.query(['-t', 'view.query'], signal);
  const events = parseJsonLines(stdout);
  const windows = events
    .filter((event) => event.type === 'view.added')
    .map((event, position) => {
      const entry = {
        index: position + 1,
        id: event.id,
        title: typeof event.title === 'string' ? event.title : '',
        app_id: typeof event.app_id === 'string' ? event.app_id : '',
        output: typeof event.output === 'string' ? event.output : '',
        width: Number.isFinite(event.width) ? event.width : 0,
        height: Number.isFinite(event.height) ? event.height : 0,
      };
      if (Number.isFinite(event.x) && Number.isFinite(event.y)) {
        entry.x = event.x;
        entry.y = event.y;
      }
      if (event.minimized === true) entry.minimized = true;
      return entry;
    });
  lastWindows = windows;
  lastOutputs = null;
  return windows;
}

async function queryOutputs(signal) {
  const stdout = await seat.query(['-t', 'output.query'], signal);
  const events = parseJsonLines(stdout);
  const layout = events.find((event) => event.type === 'output.layout');
  const outputs = Array.isArray(layout?.outputs)
    ? layout.outputs
      .filter((output) => output !== null && typeof output === 'object' && typeof output.name === 'string')
      .map((output) => ({
        name: output.name,
        x: Number.isFinite(output.x) ? output.x : 0,
        y: Number.isFinite(output.y) ? output.y : 0,
        width: Number.isFinite(output.width) ? output.width : 0,
        height: Number.isFinite(output.height) ? output.height : 0,
      }))
    : [];
  lastOutputs = outputs;
  return outputs;
}

function formatWindows(windows) {
  if (windows.length === 0) return 'windows (0): none';
  const lines = [`windows (${windows.length}):`];
  for (const window of windows) {
    const hasXY = Number.isFinite(window.x) && Number.isFinite(window.y);
    const bounds = hasXY
      ? `${window.x},${window.y} ${window.width}x${window.height}`
      : `${window.width}x${window.height} (size only; no x/y yet)`;
    const output = window.output.length > 0 ? ` [${window.output}]` : '';
    const minimized = window.minimized === true ? ' (minimized)' : '';
    lines.push(`  #${window.index} id=${window.id} title=${JSON.stringify(window.title)} app_id=${JSON.stringify(window.app_id)} @ ${bounds}${output}${minimized}`);
  }
  return lines.join('\n');
}

function resolveWindowRef(ref) {
  if (lastWindows === null) {
    throw new Error('no window list yet — call `screenshot` first so the window indices are known');
  }
  const raw = String(ref).trim();
  let target;
  if (raw.startsWith('#')) {
    const number = Number(raw.slice(1));
    if (!Number.isInteger(number) || number < 1) {
      throw new Error(`window ${JSON.stringify(ref)} is not a valid index — use #1..#${lastWindows.length} or a window id`);
    }
    target = lastWindows.find((window) => window.index === number);
  } else {
    const number = Number(raw);
    if (!Number.isInteger(number)) {
      throw new Error(`window ${JSON.stringify(ref)} must be an index (#1), a window id, or a number`);
    }
    target = lastWindows.find((window) => window.id === number) ?? lastWindows.find((window) => window.index === number);
  }
  if (target === undefined) {
    const listed = lastWindows.length === 0
      ? 'the last capture listed no windows'
      : `the last capture listed #1..#${lastWindows.length}`;
    throw new Error(`unknown window ${JSON.stringify(ref)} — ${listed} (use #1..#N or an id)`);
  }
  return target;
}

function windowVerdictFor(target, point) {
  return {
    index: target.index,
    id: target.id,
    ref: `#${target.index}`,
    approximate: point.approximate,
    basis: point.basis,
    point: [point.x, point.y],
  };
}

async function windowPoint(target, signal) {
  const hasXY = Number.isFinite(target.x) && Number.isFinite(target.y);
  if (hasXY) {
    return {
      x: Math.floor(target.x + target.width / 2),
      y: Math.floor(target.y + target.height / 2),
      approximate: false,
      basis: 'window-bounds',
      note: null,
    };
  }
  const outputs = lastOutputs ?? await queryOutputs(signal);
  const output = outputs.find((entry) => entry.name === target.output);
  if (output === undefined) {
    throw new Error(`cannot address window #${target.index}: the compositor reports a size-only rect with no x/y yet, and output ${JSON.stringify(target.output)} is not in output.query; take a fresh screenshot or pass x and y`);
  }
  const x = Math.floor(output.x + output.width / 2);
  const y = Math.floor(output.y + output.height / 2);
  return {
    x,
    y,
    approximate: true,
    basis: 'output-centre',
    note: `window #${target.index} (id=${target.id}) has a size-only rect (${target.width}x${target.height}) with no x/y from the compositor yet; used the centre of output ${output.name} at (${x}, ${y}) instead — approximate`,
  };
}

async function resolveActionWindow(windowArg, signal) {
  const target = resolveWindowRef(windowArg);
  const point = await windowPoint(target, signal);
  return { target, point, verdict: windowVerdictFor(target, point) };
}

/**
 * The fused capture: one view.query for the fresh indexed window list, one
 * grim capture (cropped when the window's x/y are known), sha256 dedup against
 * the previous frame, and a downscale to <= config.maxImageEdge on the long
 * edge. Returns the text and optional image separately so callers can merge a
 * verdict or an after-state into the same tool result.
 */
async function fusedCapture({ signal, windowArg }) {
  const windows = await queryWindows(signal);
  const notes = [];
  let geometry;
  let windowVerdict = null;
  const cropRequested = windowArg !== undefined;
  if (cropRequested) {
    const target = resolveWindowRef(windowArg);
    const hasXY = Number.isFinite(target.x) && Number.isFinite(target.y);
    windowVerdict = {
      index: target.index,
      id: target.id,
      ref: `#${target.index}`,
      approximate: !hasXY,
    };
    if (hasXY && target.width > 0 && target.height > 0) {
      geometry = `${target.x},${target.y} ${target.width}x${target.height}`;
      notes.push(`cropped to window #${target.index} (id=${target.id}) at ${geometry}`);
    } else {
      notes.push(`cannot crop window #${target.index}: compositor reports a size-only rect (${target.width}x${target.height}) with no x/y yet; captured the whole desktop instead`);
    }
  }
  const shot = await capture(signal, geometry);
  const hash = createHash('sha256').update(shot.data).digest('hex');
  captureSeq += 1;
  const seq = captureSeq;
  const unchanged = lastCaptureHash !== null && lastCaptureHash === hash;
  lastCaptureHash = hash;
  if (!unchanged) lastChangedSeq = seq;

  if (unchanged) {
    const lines = [
      `frame unchanged since capture ${lastChangedSeq}`,
      formatWindows(windows),
    ];
    if (notes.length > 0) lines.push(`note: ${notes.join('; ')}`);
    return {
      text: lines.join('\n'),
      verdict: {
        effect: 'unchanged',
        action: 'screenshot',
        window: windowVerdict,
        code: 'dedup',
        capture: seq,
        since: lastChangedSeq,
        downscaled: false,
        cropped: false,
        windows: windows.length,
      },
      image: null,
    };
  }

  let displayData = shot.data;
  let displayWidth = shot.width;
  let displayHeight = shot.height;
  let downscaled = false;
  let originalDimensions;
  if (Math.max(shot.width, shot.height) > config.maxImageEdge) {
    try {
      const decoded = decodePng(shot.data);
      const resized = resizePng(decoded, config.maxImageEdge);
      if (resized.scaled) {
        displayData = resized.data;
        displayWidth = resized.width;
        displayHeight = resized.height;
        downscaled = true;
        originalDimensions = { width: shot.width, height: shot.height };
      }
    } catch (error) {
      notes.push(`downscale skipped: ${error instanceof Error ? error.message : String(error)}`);
    }
  }

  const summary = screenshotSummary(
    {
      path: shot.path,
      width: displayWidth,
      height: displayHeight,
      bytes: displayData.length,
      ...(originalDimensions === undefined ? {} : { originalDimensions }),
    },
    notes.length > 0 ? notes.join('; ') : undefined,
  );
  return {
    text: `${summary}\n${formatWindows(windows)}`,
    verdict: {
      effect: 'captured',
      action: 'screenshot',
      window: windowVerdict,
      code: geometry === undefined ? (cropRequested ? 'uncropped' : 'ok') : 'cropped',
      capture: seq,
      downscaled,
      cropped: geometry !== undefined,
      windows: windows.length,
    },
    image: { data: displayData, mimeType: 'image/png' },
  };
}

function assertFinite(value, name) {
  if (typeof value !== 'number' || !Number.isFinite(value)) {
    throw new Error(`${name} must be a finite number, got ${JSON.stringify(value)}`);
  }
}

function assertNotches(value, name) {
  if (typeof value !== 'number' || !Number.isInteger(value)) {
    throw new Error(`${name} must be a whole number of notches, got ${JSON.stringify(value)}`);
  }
}

function validWindowArg(value) {
  if (typeof value === 'number') return Number.isInteger(value);
  if (typeof value === 'string') return value.trim().length > 0;
  return false;
}

function validateArgs(args) {
  if (args === null || typeof args !== 'object' || Array.isArray(args)) {
    throw new Error('the viewport tool takes an object of arguments');
  }
  if (typeof args.action !== 'string' || !ACTIONS.includes(args.action)) {
    throw new Error(`unknown action ${JSON.stringify(args.action)} — expected one of: ${ACTIONS.join(', ')}`);
  }
  if (args.capture_after !== undefined && typeof args.capture_after !== 'boolean') {
    throw new Error(`capture_after must be true or false, got ${JSON.stringify(args.capture_after)}`);
  }
  if (args.capture_after === true && args.action === 'screenshot') {
    throw new Error('capture_after is for input actions; screenshot already captures');
  }
  if (args.window !== undefined && !validWindowArg(args.window)) {
    throw new Error(`window must be an index (#1), a window id, or a number, got ${JSON.stringify(args.window)}`);
  }
  const windowActions = ['screenshot', 'click', 'scroll', 'drag'];
  if (args.window !== undefined && !windowActions.includes(args.action)) {
    throw new Error(`window addressing is for ${windowActions.join(', ')}, not ${args.action}`);
  }
  const hasX = args.x !== undefined;
  const hasY = args.y !== undefined;
  const pointPair = (use) => {
    if (hasX !== hasY) throw new Error(`${use} takes x and y together — give both, or neither`);
    if (hasX) {
      assertFinite(args.x, 'x');
      assertFinite(args.y, 'y');
    }
    if (args.window !== undefined && hasX) {
      throw new Error(`${use} takes either window or x and y, not both`);
    }
  };
  switch (args.action) {
    case 'screenshot':
      break;
    case 'move':
      if (!hasX || !hasY) throw new Error('move needs both x and y — the layout coordinates to put the pointer at');
      assertFinite(args.x, 'x');
      assertFinite(args.y, 'y');
      break;
    case 'click':
      pointPair('click');
      if (args.button !== undefined && !(args.button in BUTTON_CODES)) {
        throw new Error(`unknown button ${JSON.stringify(args.button)} — the buttons are left, right and middle`);
      }
      break;
    case 'scroll': {
      const dx = args.dx ?? 0;
      const dy = args.dy ?? 0;
      assertNotches(dx, 'dx');
      assertNotches(dy, 'dy');
      if (dx === 0 && dy === 0) {
        throw new Error('scroll needs dx or dy — the wheel notches to turn, positive up and right');
      }
      pointPair('scroll');
      break;
    }
    case 'drag': {
      pointPair('drag');
      if (args.button !== undefined && !(args.button in BUTTON_CODES)) {
        throw new Error(`unknown button ${JSON.stringify(args.button)} — the buttons are left, right and middle`);
      }
      if (args.to_x === undefined || args.to_y === undefined) {
        throw new Error('drag needs to_x and to_y — the layout coordinates to drag to');
      }
      assertFinite(args.to_x, 'to_x');
      assertFinite(args.to_y, 'to_y');
      break;
    }
    case 'type': {
      if (typeof args.text !== 'string' || args.text.length === 0) {
        throw new Error('type needs text — the string to type');
      }
      if ([...args.text].length > MAX_TYPE_LENGTH) {
        throw new Error(`type takes at most ${MAX_TYPE_LENGTH} characters per call; split the text into a few calls`);
      }
      break;
    }
    case 'key':
      if (typeof args.key !== 'string' || args.key.trim().length === 0) {
        throw new Error('key needs the key or chord to press, like `Return`, `Escape` or `ctrl+c`');
      }
      break;
    case 'release':
      break;
  }
}

const DESCRIPTION = [
  'See and drive the Viewport desktop this harness runs on: take a screenshot, move the pointer, click, turn the wheel, drag, type text, press keys, and release held inputs.',
  '',
  'Input goes into the real session a person is sitting at — the pointer moves on their screen and typing lands in whatever has focus — so look before you act: `screenshot` first, act in small steps, and use `capture_after: true` on an input action to see the result in the same call.',
  '',
  '`screenshot` is a fused capture: it returns the image plus the indexed window list from `view.query` (`#1 id=.. title=.. app_id=.. @ bounds`) in one result. Identical consecutive frames are deduplicated (sha256) and return "frame unchanged since capture N" with fresh window indices and no image; a frame whose long edge exceeds 1568 px is downscaled and says so. Pass `window` to crop to that window when its x/y bounds are known.',
  '',
  'Coordinates are layout pixels on the whole desktop: the same pixels as the screenshot, (0, 0) at its top-left corner. `click`, `scroll` and `drag` also accept `window: "#1"` or a window id from the last capture; the window list shows size-only rects today (the compositor has no x/y until card 3), so window addresses fall back to the centre of the window\'s output and say so as approximate.',
  '',
  'Actions: `screenshot` fuses capture and window list; `move` puts the pointer at (x, y); `click` presses and releases a button (`left`, `right`, `middle`) at the pointer, at (x, y), or at a window; `scroll` turns the wheel by (dx, dy) notches, optionally at a point or window; `drag` presses a button at (x, y) or a window (default: current pointer), moves to (to_x, to_y), and releases; `type` types text, with `\\\\n` for Return; `key` presses one named key (`Return`, `Escape`, `Tab`, arrows, `F5`, …) or a `+` chord (`ctrl+c`, `ctrl+shift+t`); `release` lets go of every key and button that could be held.',
  '',
  'Input calls are serialized one at a time, across processes sharing the socket. If a call fails or is cancelled part-way, the keys and buttons it had pressed are released before the error comes back. Every action ends with a JSON verdict line `{effect, window, code}`: seat injection is `unverifiable` and needs a re-capture, while a refusal carries the client\'s own code.',
  '',
  'This needs a running Viewport session; a refused or unanswered message is reported as an error, in the client\'s own words.',
].join('\n');

const INSTRUCTIONS = [
  'The viewport tool drives the real desktop this harness runs on: its screenshots are the live screen and its clicks, wheel turns, pointer drags and keystrokes land in the session a person is sitting at.',
  'Screenshot first — one fused capture returns both the image and the indexed window list; then act in small steps with capture_after to check the result in the same call, and keep the user told what you are about to do to their screen.',
].join(' ');

const TOOL = {
  name: 'viewport',
  description: DESCRIPTION,
  inputSchema: {
    type: 'object',
    additionalProperties: false,
    required: ['action'],
    properties: {
      action: {
        type: 'string',
        enum: [...ACTIONS],
        description: 'Which action to take.',
      },
      x: {
        type: 'number',
        description: 'Pointer x in layout pixels: required for `move`; optional for `click`, `scroll` and `drag`, which move there first.',
      },
      y: {
        type: 'number',
        description: 'Pointer y in layout pixels, beside x.',
      },
      window: {
        type: ['string', 'number'],
        description: 'Window index (`#1`) or compositor window id from the last capture, for `click`, `scroll`, `drag`, or crop-to-window on `screenshot`. Mutually exclusive with x/y.',
      },
      button: {
        type: 'string',
        enum: Object.keys(BUTTON_CODES),
        description: 'The mouse button for `click` and `drag`; defaults to left.',
      },
      dx: {
        type: 'number',
        description: 'Wheel notches to the right (negative: left), for `scroll`.',
      },
      dy: {
        type: 'number',
        description: 'Wheel notches up (negative: down), for `scroll`.',
      },
      to_x: {
        type: 'number',
        description: 'Drag end x in layout pixels, for `drag`.',
      },
      to_y: {
        type: 'number',
        description: 'Drag end y in layout pixels, for `drag`.',
      },
      text: {
        type: 'string',
        description: 'The text to type, for `type`. Newlines are Return and tabs are Tab.',
      },
      key: {
        type: 'string',
        description: 'The key or chord to press, for `key`: a name like `Return`/`Escape`/`F5`, a single character, or modifiers joined with `+` (`ctrl+alt+t`).',
      },
      capture_after: {
        type: 'boolean',
        description: 'For input actions: after the action succeeds, run the fused capture and merge its verdict and after-state (image, windows, dedup) into the same result. Skipped when the action fails.',
      },
    },
  },
};

const seat = new Seat(config.socket);

async function runSeat(messages, signal, windowVerdict) {
  try {
    await seat.run(messages, signal);
  } catch (error) {
    if (windowVerdict !== null && windowVerdict !== undefined) error.windowVerdict = windowVerdict;
    throw error;
  }
}

async function finishInput(args, signal, { human, notes = [], window = null, effect = 'unverifiable', code = 'injected' }) {
  const lines = [human, ...notes];
  const verdict = { effect, action: args.action, window, code };
  let imageBlock = null;
  if (args.capture_after === true) {
    try {
      const after = await fusedCapture({ signal });
      verdict.after = {
        capture: after.verdict.capture,
        changed: after.verdict.effect !== 'unchanged',
        effect: after.verdict.effect,
        code: after.verdict.code,
      };
      lines.push(after.text);
      if (after.image !== null) {
        imageBlock = { type: 'image', data: after.image.data.toString('base64'), mimeType: after.image.mimeType };
      }
    } catch (error) {
      const reason = error instanceof Error ? error.message : String(error);
      verdict.after = { error: reason };
      lines.push(`after-capture failed: ${reason}`);
    }
  }
  lines.push(JSON.stringify(verdict));
  const content = [{ type: 'text', text: lines.join('\n') }];
  if (imageBlock !== null) content.push(imageBlock);
  return { content };
}

async function dispatchAction(args, signal) {
  switch (args.action) {
    case 'screenshot': {
      const fused = await fusedCapture({ signal, windowArg: args.window });
      const content = [{ type: 'text', text: `${fused.text}\n${JSON.stringify(fused.verdict)}` }];
      if (fused.image !== null) {
        content.push({ type: 'image', data: fused.image.data.toString('base64'), mimeType: fused.image.mimeType });
      }
      return { content };
    }
    case 'move': {
      await runSeat([pointerMessage(args.x, args.y)], signal, null);
      return finishInput(args, signal, {
        human: `Moved the pointer to (${args.x}, ${args.y}).`,
      });
    }
    case 'click': {
      const button = args.button ?? 'left';
      let x = args.x;
      let y = args.y;
      let windowInfo = null;
      const notes = [];
      if (args.window !== undefined) {
        const resolved = await resolveActionWindow(args.window, signal);
        x = resolved.point.x;
        y = resolved.point.y;
        windowInfo = resolved.verdict;
        if (resolved.point.note !== null) notes.push(resolved.point.note);
      }
      const messages = [];
      if (x !== undefined) messages.push(pointerMessage(x, y));
      messages.push(buttonMessage(BUTTON_CODES[button], true), buttonMessage(BUTTON_CODES[button], false));
      await runSeat(messages, signal, windowInfo);
      const where = x === undefined ? ' at the pointer' : ` at (${x}, ${y})`;
      return finishInput(args, signal, {
        human: `Clicked the ${button} button${where}.`,
        notes,
        window: windowInfo,
      });
    }
    case 'scroll': {
      const dx = args.dx ?? 0;
      const dy = args.dy ?? 0;
      let x = args.x;
      let y = args.y;
      let windowInfo = null;
      const notes = [];
      if (args.window !== undefined) {
        const resolved = await resolveActionWindow(args.window, signal);
        x = resolved.point.x;
        y = resolved.point.y;
        windowInfo = resolved.verdict;
        if (resolved.point.note !== null) notes.push(resolved.point.note);
      }
      const messages = [];
      if (x !== undefined) messages.push(pointerMessage(x, y));
      messages.push(scrollMessage(dx, dy));
      await runSeat(messages, signal, windowInfo);
      const at = x === undefined ? '' : ` at (${x}, ${y})`;
      return finishInput(args, signal, {
        human: `Scrolled ${scrollPhrase(dx, dy)}${at}.`,
        notes,
        window: windowInfo,
      });
    }
    case 'drag': {
      const button = args.button ?? 'left';
      let x = args.x;
      let y = args.y;
      let windowInfo = null;
      const notes = [];
      if (args.window !== undefined) {
        const resolved = await resolveActionWindow(args.window, signal);
        x = resolved.point.x;
        y = resolved.point.y;
        windowInfo = resolved.verdict;
        if (resolved.point.note !== null) notes.push(resolved.point.note);
      }
      const messages = [];
      if (x !== undefined) messages.push(pointerMessage(x, y));
      messages.push(buttonMessage(BUTTON_CODES[button], true));
      messages.push(pointerMessage(args.to_x, args.to_y));
      messages.push(buttonMessage(BUTTON_CODES[button], false));
      await runSeat(messages, signal, windowInfo);
      const human = x === undefined
        ? `Dragged the ${button} button to (${args.to_x}, ${args.to_y}) from the pointer.`
        : `Dragged the ${button} button from (${x}, ${y}) to (${args.to_x}, ${args.to_y}).`;
      return finishInput(args, signal, {
        human,
        notes,
        window: windowInfo,
      });
    }
    case 'type': {
      await runSeat(typeText(args.text), signal, null);
      return finishInput(args, signal, {
        human: typeSummary(args.text),
      });
    }
    case 'key': {
      await runSeat(chordMessages(args.key), signal, null);
      return finishInput(args, signal, {
        human: `Pressed ${canonicalChord(args.key)}.`,
      });
    }
    case 'release': {
      const report = await seat.releaseAll(signal);
      const failed = report.failed.length > 0;
      return finishInput(args, signal, {
        human: releaseSummary(report),
        effect: 'unverifiable',
        code: failed ? 'release_failed' : 'released',
      });
    }
    default:
      throw new Error(`unknown action ${JSON.stringify(args.action)}`);
  }
}

async function callTool(params, signal) {
  const args = params?.arguments;
  try {
    validateArgs(args);
    if (signal?.aborted) throw aborted();
    return await dispatchAction(args, signal);
  } catch (error) {
    const action = args !== null && typeof args === 'object' && typeof args.action === 'string' ? args.action : null;
    if (error.verdict === undefined) {
      let effect = error.effect;
      let code = error.exitCode ?? error.code;
      if (effect === undefined) {
        if (error.name === 'AbortError') {
          effect = 'aborted';
          code = 'aborted';
        } else if (error.kind === 'validation') {
          effect = 'refused';
          code = 'invalid_arguments';
        } else {
          effect = 'refused';
          code = code ?? 'error';
        }
      }
      error.verdict = {
        effect,
        action,
        window: error.windowVerdict ?? null,
        code,
      };
    }
    throw error;
  }
}

const controllers = new Map();
const cancelledIds = new Set();

async function handle(message) {
  if (message === null || typeof message !== 'object' || message.jsonrpc !== '2.0') return null;

  if (message.method === 'notifications/cancelled') {
    const id = message.params?.requestId;
    const controller = controllers.get(id);
    if (controller !== undefined) {
      controller.abort();
      controllers.delete(id);
    } else if (id !== undefined) {
      cancelledIds.add(id);
      const timer = setTimeout(() => cancelledIds.delete(id), 60_000);
      timer.unref?.();
    }
    return null;
  }
  if (message.id === undefined || typeof message.method !== 'string') return null;

  const reply = (result) => ({ jsonrpc: '2.0', id: message.id, result });
  try {
    switch (message.method) {
      case 'initialize':
        return reply({
          protocolVersion: typeof message.params?.protocolVersion === 'string'
            ? message.params.protocolVersion
            : PROTOCOL_VERSION,
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: SERVER_NAME, version: SERVER_VERSION },
          instructions: INSTRUCTIONS,
        });
      case 'ping':
        return reply({});
      case 'tools/list':
        return reply({ tools: [TOOL] });
      case 'tools/call': {
        const controller = new AbortController();
        if (cancelledIds.delete(message.id)) controller.abort();
        controllers.set(message.id, controller);
        try {
          return reply(await callTool(message.params, controller.signal));
        } catch (error) {
          const base = error instanceof Error ? error.message : String(error);
          const text = error?.verdict === undefined ? base : `${base}\n${JSON.stringify(error.verdict)}`;
          return reply({ content: [{ type: 'text', text }], isError: true });
        } finally {
          controllers.delete(message.id);
        }
      }
      case 'resources/list':
        return reply({ resources: [] });
      case 'prompts/list':
        return reply({ prompts: [] });
      default:
        return {
          jsonrpc: '2.0',
          id: message.id,
          error: { code: -32601, message: `Method not found: ${message.method}` },
        };
    }
  } catch (error) {
    const detail = error instanceof Error ? error.message : String(error);
    return {
      jsonrpc: '2.0',
      id: message.id,
      error: { code: -32603, message: `Internal error: ${detail}` },
    };
  }
}

function write(message) {
  if (message === null || message === undefined) return;
  process.stdout.write(`${JSON.stringify(message)}\n`);
}

async function processMessage(message) {
  if (Array.isArray(message)) {
    const responses = await Promise.all(message.map(handle));
    const batch = responses.filter((response) => response !== null);
    if (batch.length > 0) write(batch);
  } else {
    write(await handle(message));
  }
}

process.stdout.on('error', (error) => {
  if (error.code === 'EPIPE') process.exit(0);
  throw error;
});

const input = createInterface({ input: process.stdin, crlfDelay: Infinity, terminal: false });
let queue = Promise.resolve();
input.on('line', (line) => {
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }
  // Cancellation has to reach an in-flight call immediately; queueing it
  // behind that call would make it arrive only after the work finished.
  if (!Array.isArray(message) && message?.method === 'notifications/cancelled') {
    void handle(message).catch((error) => {
      process.stderr.write(`mcp-viewport: ${error instanceof Error ? error.stack : String(error)}\n`);
    });
    return;
  }
  queue = queue.then(() => processMessage(message)).catch((error) => {
    process.stderr.write(`mcp-viewport: ${error instanceof Error ? error.stack : String(error)}\n`);
  });
});
