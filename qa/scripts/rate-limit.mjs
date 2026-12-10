#!/usr/bin/env node
/**
 * mini-chat 登录 / 注册限流测试。
 *
 * 注意：服务端按 clientIP（RemoteAddr 主机部分）维护内存令牌桶。
 * 在 Windows 上通过 127.0.0.x 访问同一监听端口时，服务端看到的来源 IP
 * 会被归并为同一个回环地址，因此本脚本不依赖多源 IP 隔离。
 * 请在**刚启动/重启**的 QA 后端上运行，避免前面用例消耗令牌：
 *   PORT=18791 node qa/scripts/rate-limit.mjs
 */

import { randomUUID } from 'node:crypto';

const PORT = Number(process.env.PORT ?? 18791);
const IP = process.env.QA_IP ?? '127.0.0.1';
const BASE = `http://${IP}:${PORT}`;
const RUN = randomUUID().replace(/-/g, '').slice(0, 6);

let passed = 0;
const failures = [];
const observations = [];

function check(cond, label, detail = '') {
  if (cond) {
    passed += 1;
    console.log(`  ✓ ${label}`);
  } else {
    failures.push(`${label}${detail ? ` — ${detail}` : ''}`);
    console.error(`  ✗ ${label}${detail ? ` — ${detail}` : ''}`);
  }
}

function observe(label, value) {
  observations.push(`${label}: ${value}`);
  console.log(`  · ${label}: ${value}`);
}

async function api(method, path, body) {
  const headers = {};
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const res = await fetch(BASE + path, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      // ignore
    }
  }
  return { status: res.status, data };
}

async function main() {
  console.log('\n## 登录限流');
  const statuses = [];
  for (let i = 0; i < 20; i += 1) {
    const res = await api('POST', '/api/auth/login', { username: 'alice', password: 'wrong-password' });
    statuses.push(res.status);
  }
  check(statuses.every((s) => s === 401), '前 20 次错误登录均返回 401', statuses.join(','));
  let res = await api('POST', '/api/auth/login', { username: 'alice', password: 'wrong-password' });
  check(res.status === 429 && res.data?.error?.code === 'RATE_LIMITED', '第 21 次登录 → 429 RATE_LIMITED', `status=${res.status}`);
  const limited = await api('POST', '/api/auth/login', { username: 'bob', password: '123456' });
  check(limited.status === 429, '限流按 IP 生效（正确密码的 bob 同样被限）', `status=${limited.status}`);

  observe('等待 3.2s 让令牌桶补充 1 个令牌', '…');
  await new Promise((resolve) => setTimeout(resolve, 3200));
  res = await api('POST', '/api/auth/login', { username: 'alice', password: 'wrong-password' });
  check(res.status === 401, '等待后恢复为 401（不会永久误伤）', `status=${res.status}`);
  res = await api('POST', '/api/auth/login', { username: 'alice', password: 'wrong-password' });
  check(res.status === 429, '补充的令牌用完后再次 429', `status=${res.status}`);

  console.log('\n## 注册限流');
  const username = `rl_${RUN}`;
  const regStatuses = [];
  for (let i = 0; i < 20; i += 1) {
    const r = await api('POST', '/api/auth/register', { username, password: '123456', nickname: 'R' });
    regStatuses.push(r.status);
  }
  check(regStatuses[0] === 201, '注册限流桶内首次注册成功', regStatuses.slice(0, 4).join(','));
  check(regStatuses.slice(1).every((s) => s === 409), '同一 IP 的重复注册返回 409（未提前触发 429）', regStatuses.join(','));
  check(!regStatuses.includes(429), '20 次以内注册不触发 429');
  res = await api('POST', '/api/auth/register', { username: `${username}x`, password: '123456', nickname: 'R2' });
  check(res.status === 429 && res.data?.error?.code === 'RATE_LIMITED', '第 21 次注册 → 429 RATE_LIMITED', `status=${res.status}`);

  console.log(`\n${'-'.repeat(60)}`);
  console.log(`通过 ${passed} 项，失败 ${failures.length} 项，观察项 ${observations.length} 项。`);
  for (const failure of failures) console.error(`  ✗ ${failure}`);
  for (const obs of observations) console.log(`  · ${obs}`);
  process.exit(failures.length === 0 ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(2);
});
