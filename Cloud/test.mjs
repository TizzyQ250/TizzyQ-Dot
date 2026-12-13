// Run with node --test Cloud/test.mjs. Loopback and a temporary fake CLI only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { once } from 'node:events';
import { spawn } from 'node:child_process';
import { randomBytes, randomUUID } from 'node:crypto';
import { chmodSync, mkdtempSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { createServer } from 'node:net';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';

const project = '离线项目';
const token = randomBytes(32).toString('hex');
const taskId = 'task_test_7485';
const prompt = '--env wrong $(echo injected) 只检查视图';
const payload = { requestId: randomUUID(), project, prompt };

const fixture = `
const fs = require('node:fs');
const args = process.argv.slice(2);
if (process.env.DOT_TOKEN_FILE || process.env.DOT_SUBMIT || process.env.OPENAI_API_KEY) process.exit(90);
fs.appendFileSync('calls', JSON.stringify(args) + '\\n');
const mode = fs.readFileSync('mode','utf8');
switch (args.slice(0,2).join(' ')) {
  case 'login status':
    console.error(mode === 'key' ? 'Logged in using an API key' : 'Logged in using ChatGPT');
    process.exit(mode === 'signed-out' ? 1 : 0);
  case 'cloud list':
    if (mode === 'denied') { console.error('HTTP 401 HIDDEN'); process.exit(1); }
    if (mode === 'removed') { console.error("unrecognized subcommand 'cloud'"); process.exit(2); }
    console.log(JSON.stringify({ tasks: [{ title: 'HIDDEN', environment_id: 'env_fixture' }] }));
    break;
  case 'cloud exec':
    if (mode === 'broken') console.log('https://invalid.test/codex/tasks/task_untrusted');
    else console.log('https://chatgpt.com/codex/tasks/${taskId}');
    break;
  case 'cloud status':
    console.log('[' + mode + '] HIDDEN [READY]');
    process.exit(mode === 'READY' ? 0 : 1);
  default: process.exit(99);
}
`;

async function harness(t) {
  const dir = mkdtempSync(join(tmpdir(), 'dot-cloud-'));
  const bin = join(dir, 'bin');
  mkdirSync(bin);
  const tokenFile = join(dir, 'secret');
  const state = join(dir, 'data');
  writeFileSync(tokenFile, token + '\n', { mode: 0o600 });
  writeFileSync(join(bin, 'codex'), '#!' + process.execPath + '\n' + fixture, { mode: 0o700 });
  writeFileSync(join(dir, 'calls'), '');
  const mode = value => writeFileSync(join(dir, 'mode'), value);
  const calls = () => readFileSync(join(dir, 'calls'), 'utf8').split('\n').filter(Boolean).map(x => JSON.parse(x));
  mode('PENDING');
  let child, url, logs = '';
  async function stop() {
    if (child && child.exitCode === null && !child.signalCode) {
      const done = once(child, 'exit');
      child.kill();
      await done;
    }
  }
  t.after(async () => {
    await stop();
    rmSync(dir, { recursive: true, force: true });
    assert.equal(logs, '');
  });
  async function start(overrides = {}) {
    await stop();
    const listener = createServer().listen(0, '127.0.0.1');
    await once(listener, 'listening');
    const port = listener.address().port;
    await new Promise(resolve => listener.close(resolve));
    url = 'http://127.0.0.1:' + port;
    child = spawn(process.execPath, [fileURLToPath(new URL('./server.mjs', import.meta.url))], {
      cwd: dir, env: {
        PATH: bin, HOME: dir, PORT: String(port), DOT_PROJECT: project, DOT_CODEX_ENV: 'env_fixture',
        DOT_SUBMIT: '1', DOT_STATE_DIR: state, DOT_TOKEN_FILE: tokenFile, ...overrides
      }, stdio: ['ignore', 'pipe', 'pipe']
    });
    for (const stream of [child.stdout, child.stderr]) stream.on('data', data => { logs += data; });
    for (let i = 0; i < 100; i++) {
      const response = await fetch(url + '/healthz').catch(() => null);
      if (response) { assert.deepEqual(await response.json(), { ok: true }); return; }
      await delay(30);
    }
    assert.fail('Loopback server did not start');
  }
  async function request(path, body, key = token) {
    const response = await fetch(url + path, {
      method: body === undefined ? 'GET' : 'POST',
      headers: { authorization: 'Bearer ' + key, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body)
    });
    assert.equal(response.headers.has('access-control-allow-origin'), false);
    const data = await response.json();
    assert.equal(data.ok, response.ok);
    for (const prop of ['project', 'message']) assert.equal(typeof data[prop], 'string');
    for (const prop of ['ready', 'canSubmit']) assert.equal(typeof data[prop], 'boolean');
    for (const marker of [prompt, token, 'HIDDEN']) assert.ok(!JSON.stringify(data).includes(marker));
    return { ...data, status: response.status };
  }
  const post = (data = payload) => request('/v1/tasks', data);
  return { mode, calls, start, request, post, state, tokenFile };
}

test('readiness requires local login, authenticated list, and separate submit consent', async t => {
  const h = await harness(t);
  await h.start({ DOT_TOKEN_FILE: '', DOT_CODEX_ENV: '', DOT_PROJECT: '' });
  assert.equal((await h.request('/v1/status')).status, 401);
  await h.start({ DOT_SUBMIT: '0' });
  assert.equal((await h.request('/v1/status', undefined, 'opaque')).status, 401);
  assert.equal((await h.post()).status, 403);
  assert.deepEqual(h.calls(), []);
  h.mode('signed-out');
  assert.equal((await h.request('/v1/status')).ready, false);
  assert.deepEqual(h.calls(), [['login', 'status']]);
  h.mode('key');
  assert.equal((await h.request('/v1/status')).ready, false);
  assert.ok(!h.calls().some(args => args[1] === 'list'));
  h.mode('denied');
  assert.equal((await h.request('/v1/status')).ready, false);
  h.mode('removed');
  const removed = await h.request('/v1/status');
  assert.equal(removed.ready, false);
  assert.ok(removed.message.includes('codex cloud'));
  h.mode('PENDING');
  const status = await h.request('/v1/status');
  assert.equal(status.ready, true);
  assert.equal(status.canSubmit, false);
  assert.deepEqual(h.calls().at(-1), ['cloud', 'list', '--env', 'env_fixture', '--limit', '1', '--json']);
  await h.start({ DOT_STATE_DIR: '' });
  assert.equal((await h.post()).status, 403);
  const replacement = randomBytes(32).toString('base64url');
  writeFileSync(h.tokenFile, replacement);
  assert.equal((await h.request('/v1/status')).status, 401);
  assert.equal((await h.request('/v1/status', undefined, replacement)).ready, true);
  writeFileSync(h.tokenFile, 'sk-' + replacement);
  assert.equal((await h.request('/v1/status', undefined, 'sk-' + replacement)).status, 401);
  assert.ok(!h.calls().some(a => a[1] === 'exec'));
});

test('fixed arguments, task ownership, duplicate POSTs and restart recovery', async t => {
  const h = await harness(t);
  await h.start();
  const status = await h.request('/v1/status');
  assert.equal(status.project, project);
  assert.equal(status.canSubmit, true);
  assert.equal((await h.request('/v1/tasks/' + taskId)).status, 404);
  for (const changes of [{ project: 'other' }, { prompt: 'x'.repeat(601) }, { prompt: '-' },
    { prompt: '\x00' }, { prompt: token }, { requestId: '../x' }, { branch: 'other' }]) {
    assert.equal((await h.post({ ...payload, ...changes })).status, 400);
  }
  assert.equal((await h.post({ ...payload, prompt: 'x'.repeat(10000) })).status, 413);
  assert.deepEqual(h.calls().map(a => a[1]), ['status', 'list']);
  const replies = await Promise.all([h.post(), h.post()]);
  assert.ok(replies.some(r => r.status === 201 && r.taskId === taskId && r.state === 'queued'));
  assert.ok(replies.every(r => [200, 201, 409].includes(r.status)));
  assert.deepEqual(h.calls().filter(a => a[1] === 'exec'), [
    ['cloud', 'exec', '--env', 'env_fixture', '--branch', 'main', '--', prompt]
  ]);
  for (const file of readdirSync(h.state)) {
    const raw = readFileSync(join(h.state, file), 'utf8');
    assert.ok(!raw.includes(prompt) && !raw.includes(token));
  }
  await h.start();
  assert.equal((await h.post()).taskId, taskId);
  assert.equal((await h.post({ ...payload, prompt: 'different' })).status, 409);
  assert.equal(h.calls().filter(a => a[1] === 'exec').length, 1);
  for (const [mode, expected] of Object.entries({
    PENDING: 'queued', RUNNING: 'running', READY: 'completed', APPLIED: 'completed', ERROR: 'failed', FUTURE: 'unknown'
  })) {
    h.mode(mode);
    assert.equal((await h.request('/v1/tasks/' + taskId)).state, expected);
    assert.deepEqual(h.calls().at(-1), ['cloud', 'status', taskId]);
  }
  await h.start({ DOT_BRANCH: 'other' });
  assert.equal((await h.request('/v1/tasks/' + taskId)).status, 404);
  chmodSync(h.state, 0o755);
  assert.equal((await h.post()).status, 403);
});

test('an ambiguous creation cannot be replayed or used to register an arbitrary task', async t => {
  const h = await harness(t);
  await h.start();
  h.mode('denied');
  assert.equal((await h.post()).status, 503);
  assert.equal(h.calls().filter(a => a[1] === 'exec').length, 0);
  h.mode('broken');
  assert.equal((await h.post()).status, 502);
  await h.start();
  assert.equal((await h.post()).status, 409);
  assert.equal((await h.request('/v1/tasks/task_untrusted')).status, 404);
  assert.equal(h.calls().filter(a => a[1] === 'exec').length, 1);
});

test('bounded submission attempts while the upstream rejects access', async t => {
  const h = await harness(t);
  h.mode('denied');
  await h.start();
  for (let n = 0; n < 6; n++) assert.equal((await h.post()).status, 503);
  assert.equal((await h.post()).status, 429);
  assert.equal(h.calls().filter(a => a[1] === 'exec').length, 0);
});
