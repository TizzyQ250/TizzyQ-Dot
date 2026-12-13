/**
 * Private Codex Cloud relay. Node 22+, no npm dependencies.
 * Expose only behind authenticated-device networking and HTTPS.
 * The service account's Codex login and state directory must be private.
 */
import { createServer } from 'node:http';
import { createHash, createHmac, timingSafeEqual } from 'node:crypto';
import { accessSync, closeSync, constants, fsyncSync, lstatSync, mkdirSync, openSync,
  readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { spawn } from 'node:child_process';

process.umask(0o077);
const env = process.env;
const environment = env.DOT_CODEX_ENV || '';
const branch = env.DOT_BRANCH || 'main';
const alias = (env.DOT_PROJECT || '').trim();
const project = [...alias].length <= 80 && !/\p{C}/u.test(alias) ? alias : '';
const configured = project && /^[a-zA-Z0-9][a-zA-Z0-9_-]{0,127}$/.test(environment)
    && /^[a-zA-Z0-9_][a-zA-Z0-9._/-]{0,199}$/.test(branch)
    && !/(?:\.\.|\/\/|\/\.|\.lock(?:\/|$)|[./]$)/.test(branch);
const stateDir = env.DOT_STATE_DIR;
const hash = text => createHash('sha256').update(text).digest();
const scope = hash(JSON.stringify([project, environment, branch])).toString('hex');
const validId = id => typeof id === 'string' && /^[A-Za-z0-9_][A-Za-z0-9_-]{0,127}$/.test(id);
const requestPattern = /^[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}$/i;
const maxBody = 8192;

function getSecret() {
  try {
    const file = env.DOT_TOKEN_FILE;
    const stat = lstatSync(file);
    if (!stat.isFile() || stat.size > 258) return;
    const secret = readFileSync(file, 'utf8').trim();
    if (/^(?:sk-|gh[porsu]_|github_pat_)/i.test(secret) || project.includes(secret)) return;
    if (/^[\da-f]+$/i.test(secret) ? secret.length === 64 : /^[A-Za-z0-9_-]{43,256}$/.test(secret)) return secret;
  } catch { /* Missing or invalid configuration keeps the relay closed. */ }
}

function storage(writable = false) {
  try {
    if (!stateDir) return false;
    if (writable) mkdirSync(stateDir, { recursive: true, mode: 0o700 });
    const stat = lstatSync(stateDir);
    if (!stat.isDirectory() || (stat.mode & 0o077) || stat.uid !== process.getuid()) return false;
    accessSync(stateDir, constants.R_OK | constants.X_OK | (writable ? constants.W_OK : 0));
    return true;
  } catch { return false; }
}
const canWrite = () => env.DOT_SUBMIT === '1' && storage(true);
const recordName = (kind, value) => join(stateDir, kind + '-' + hash(value).toString('hex'));
function readRecord(name) {
  try { return JSON.parse(readFileSync(name, 'utf8')); }
  catch (error) { if (error.code !== 'ENOENT') throw error; }
}
function createRecord(name, contents) {
  writeFileSync(name, JSON.stringify(contents), { flag: 'wx', mode: 0o600, flush: true });
}
function syncDirectory() {
  const fd = openSync(stateDir, 'r');
  try { fsyncSync(fd); } finally { closeSync(fd); }
}

// CLI arguments are built here, never by the client. Do not forward server secrets,
// GitHub tokens, request headers or a caller-supplied executable/configuration.
const childEnv = { NO_COLOR: '1', TERM: 'dumb' };
for (const key of ['PATH', 'HOME', 'CODEX_HOME', 'TMPDIR', 'USER', 'LANG', 'SSL_CERT_FILE',
  'SSL_CERT_DIR', 'HTTPS_PROXY', 'HTTP_PROXY', 'NO_PROXY']) {
  if (env[key]) childEnv[key] = env[key];
}
function codex(args, timeout = 12000) {
  return new Promise(resolve => {
    const child = spawn('codex', args, {
      shell: false, detached: true, env: childEnv, stdio: ['ignore', 'pipe', 'pipe']
    });
    let output = '', diagnostic = '', stopped = false;
    function stop() {
      stopped = true;
      // Stop both the npm wrapper and its native CLI subprocess, if present.
      try { if (child.pid) process.kill(-child.pid, 'SIGKILL'); } catch { /* already exited */ }
    }
    const timer = setTimeout(stop, timeout);
    function capture(stream, store) {
      stream.setEncoding('utf8');
      stream.on('data', text => {
        if (!stopped) store(text);
        if (output.length + diagnostic.length > 65536) stop();
      });
    }
    capture(child.stdout, text => { output += text; });
    capture(child.stderr, text => { diagnostic += text; });
    child.on('error', () => { stopped = true; });
    child.on('close', code => {
      clearTimeout(timer);
      const denied = /\b(?:401|403|unauthorized|forbidden)\b/i.test(diagnostic);
      const chatgpt = /^Logged in using ChatGPT\s*$/m.test(diagnostic) || /^Logged in using ChatGPT\s*$/m.test(output);
      const unsupported = /(?:unrecognized|unknown|unexpected) (?:subcommand|argument)/i.test(diagnostic);
      resolve({ code: stopped ? null : code, output: stopped ? '' : output.trim(), denied, chatgpt, unsupported });
    });
  });
}

const authFailure = 'Codex Cloud 拒绝访问，请检查服务端 ChatGPT 登录和项目权限。';
const uncertain = '尚未确认任务是否创建，请在 Codex Cloud 核对。请勿换编号重新提交。';
async function probe() {
  const login = await codex(['login', 'status'], 5000);
  if (login.code !== 0 || !login.chatgpt) return '请在服务端使用 ChatGPT 登录 Codex CLI。此中继不接受 API 密钥登录。';
  const list = await codex(['cloud', 'list', '--env', environment, '--limit', '1', '--json']);
  if (list.denied) return authFailure;
  if (list.unsupported) return '当前 CLI 不支持 codex cloud，请切换到部署文档指定的版本。';
  if (list.code === 0) {
    try {
      const { tasks } = JSON.parse(list.output);
      if (Array.isArray(tasks) && tasks.every(t => !t.environment_id || t.environment_id === environment)) return;
    } catch { /* An unrecognized response cannot demonstrate readiness. */ }
  }
  return '无法确认 Codex Cloud 环境，请检查网络、环境 ID 和 CLI 版本。';
}
function taskFromExec(text) {
  const match = /^https:\/\/(?:chatgpt\.com|chat\.openai\.com)\/codex\/tasks\/([A-Za-z0-9_-]+)\/?$/.exec(text);
  const id = match?.[1] || (/^task_[A-Za-z0-9_-]+$/.test(text) ? text : '');
  return validId(id) ? id : null;
}
function taskState({ output, code }) {
  // 'codex cloud status' exits 1 even for a normal [PENDING] or [APPLIED].
  const tag = /^\[([A-Z_]+)\](?:\s|$)/.exec(output)?.[1];
  if (![0, 1].includes(code) || (!tag && code !== 0)) return;
  switch (tag) {
    case 'PENDING': case 'QUEUED': return 'queued';
    case 'RUNNING': case 'IN_PROGRESS': return 'running';
    case 'READY': case 'APPLIED': case 'COMPLETED': return 'completed';
    case 'ERROR': case 'FAILED': case 'CANCELED': case 'CANCELLED': return 'failed';
    default: return 'unknown';
  }
}

function quota(count) {
  let left = count, until = Date.now() + 60000;
  return () => {
    if (Date.now() >= until) { left = count; until = Date.now() + 60000; }
    return left-- > 0;
  };
}
const requestBudget = quota(120), authenticatedBudget = quota(60), submitBudget = quota(6);
let active = 0;

async function submit(req, send, secret) {
  if (!canWrite()) return send(403, '任务提交未开启，请检查写入开关和私有存储目录。');
  if (!/^application\/json(?:\s*;\s*charset=utf-8)?$/i.test(req.headers['content-type'] || '')
      || req.headers['content-encoding']) return send(415, '仅接受 UTF-8 JSON。');
  if (Number(req.headers['content-length']) > maxBody) return send(413, '请求过大。');
  let body;
  try {
    const chunks = [];
    let size = 0;
    for await (const chunk of req.iterator({ destroyOnReturn: false })) {
      size += chunk.length;
      if (size > maxBody) return send(413, '请求过大。');
      chunks.push(chunk);
    }
    body = JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(chunks)));
  } catch { return send(400, '无法解析请求。'); }
  if (!body || Object.keys(body).sort().join(',') !== 'project,prompt,requestId'
      || body.project !== project || typeof body.requestId !== 'string' || !requestPattern.test(body.requestId)
      || typeof body.prompt !== 'string' || !body.prompt.trim() || body.prompt.trim() === '-'
      || body.prompt.includes(secret)
      || !body.prompt.isWellFormed() || [...body.prompt].length > 600
      || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(body.prompt)) {
    return send(400, '请检查项目名、请求编号和任务内容，限 600 字。');
  }

  // A durable exclusive reservation precedes the sole external side effect.
  // A crash, timeout or ambiguous response leaves the reservation in place.
  const id = body.requestId.toLowerCase();
  const name = recordName('request', id);
  const fingerprint = createHmac('sha256', secret).update(JSON.stringify([scope, id, body.prompt])).digest('hex');
  const replay = record => {
    if (record?.fingerprint !== fingerprint) return send(409, '此请求编号已使用，请核对原任务。');
    if (!validId(record.taskId)) return send(409, uncertain);
    return send(200, '该请求已提交。', { ready: true, taskId: record.taskId, state: 'queued' });
  };
  const prior = readRecord(name);
  if (prior) return replay(prior);
  if (!submitBudget()) return send(429, '提交过于频繁，请稍后重试。');
  const error = await probe();
  if (error) return send(503, error);
  if (req.socket.destroyed) return;
  if (getSecret() !== secret || !canWrite()) return send(403, '配置已更新，请重新配对。');
  try {
    createRecord(name, { fingerprint });
    syncDirectory();
  }
  catch (error) {
    if (error.code === 'EEXIST') return replay(readRecord(name));
    throw error;
  }
  const result = await codex(['cloud', 'exec', '--env', environment, '--branch', branch, '--', body.prompt], 20000);
  const taskId = result.code === 0 && taskFromExec(result.output);
  if (!taskId || taskId.includes(secret)) return send(502, uncertain);
  try {
    createRecord(recordName('task', taskId), { scope });
    createRecord(name + '.result', { fingerprint, taskId });
    renameSync(name + '.result', name);
    syncDirectory();
  } catch { return send(503, uncertain); }
  send(201, '已提交至 Codex Cloud。', { ready: true, taskId, state: 'queued' });
}

async function handle(req, res) {
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('X-Content-Type-Options', 'nosniff');
  if (req.method === 'GET' && req.url === '/healthz') return res.end('{"ok":true}');
  let authenticated = false;
  function send(code, message, extra = {}) {
    res.statusCode = code;
    if (!req.complete) res.setHeader('Connection', 'close');
    res.end(JSON.stringify({
      ok: code < 300, message, project: authenticated ? project : '', ready: false,
      canSubmit: extra.ready === true && canWrite(), ...extra
    }));
  }
  if (!requestBudget()) return send(429, '请求过于频繁。');
  const secret = getSecret();
  if (!secret || req.headersDistinct.authorization?.length !== 1
      || !timingSafeEqual(hash(req.headers.authorization), hash('Bearer ' + secret))) {
    return send(401, '请检查中继访问令牌。');
  }
  authenticated = true;
  if (!configured) return send(503, '中继项目尚未配置完成。');
  if (!authenticatedBudget() || active >= 4) return send(429, '服务繁忙，请稍后重试。');
  active++;
  try {
    if (req.method === 'GET' && req.url === '/v1/status') {
      const error = await probe();
      if (error) return send(503, error);
      return send(200, canWrite() ? 'Codex Cloud 可用，可提交任务。' : 'Codex Cloud 可用，当前只读。', { ready: true });
    }
    if (req.method === 'POST' && req.url === '/v1/tasks') return await submit(req, send, secret);
    const path = /^\/v1\/tasks\/([a-zA-Z0-9_-]{1,128})$/.exec(req.url);
    if (req.method === 'GET' && path) {
      const taskId = path[1];
      if (!validId(taskId) || !storage() || readRecord(recordName('task', taskId))?.scope !== scope) {
        return send(404, '没有找到本中继提交的任务。');
      }
      const result = await codex(['cloud', 'status', taskId]);
      const state = taskState(result);
      if (!state) return send(502, result.denied ? authFailure : '无法获取任务进度。');
      return send(200, '已查询任务。', { ready: true, taskId, state });
    }
    return send(404, '没有此接口。');
  } catch {
    send(503, '中继不可用，请检查本机 CLI 和私有存储。');
  } finally { active--; }
}

const server = createServer({
  maxHeaderSize: 8192, headersTimeout: 6000, requestTimeout: 12000, keepAliveTimeout: 3000,
  connectionsCheckingInterval: 1000
}, handle);
server.maxConnections = 32;
server.maxRequestsPerSocket = 60;
server.on('error', () => { console.error('无法启动中继，请检查端口和监听地址。'); process.exitCode = 1; });
const port = Number(env.PORT || 8787);
if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error('Invalid port');
server.listen(port, env.HOST || '127.0.0.1');
