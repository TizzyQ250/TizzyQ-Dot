// Only personal Docker volumes retain the CLI session, random pairing token and receipts.
import fs from 'node:fs';
import crypto from 'node:crypto';
process.umask(0o077);
const path = process.env.DOT_TOKEN_FILE;
const command = process.argv[2] || 'start';
if (!path) throw new Error('Missing pairing file location');
if (command === 'start') {
  if (!fs.existsSync(path)) fs.writeFileSync(path, crypto.randomBytes(32).toString('hex'), {mode: 0o600, flag: 'wx'});
  await import('./server.mjs');
} else if (command === 'rotate') {
  fs.writeFileSync(path + '.next', crypto.randomBytes(32).toString('hex'), {mode: 0o600, flag: 'wx'});
  fs.renameSync(path + '.next', path);
  console.log('已更换配对令牌。旧令牌立即失效。');
} else if (command === 'pair') {
  if (!process.stdout.isTTY) throw new Error('需要在个人终端查看。');
  console.log('请仅将下方配对令牌填写在自己 iPhone 的「云端与账号」。切勿分享。');
  console.log(fs.readFileSync(path, 'utf8').trim());
} else if (command === 'check') {
  const token = fs.readFileSync(path,'utf8').trim();
  const response = await fetch('http://127.0.0.1:8787/v1/status', {
    headers: {Authorization: 'Bearer ' + token}, signal: AbortSignal.timeout(35000)
  });
  const result = await response.json();
  console.log(result.message);
  if (!response.ok || !result.ready) process.exitCode = 3;
} else { process.exitCode = 64; }
