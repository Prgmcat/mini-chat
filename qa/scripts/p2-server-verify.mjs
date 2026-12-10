#!/usr/bin/env node
/**
 * P2-1 独立复核：POST 请求体在首个 JSON 文档之后不得有内容。
 *
 * 目标：临时 QA 后端（默认 http://127.0.0.1:18791，JWT_SECRET=qa-secret）。
 * 覆盖 register / login / dm / group / read，并确认被拒绝的请求没有副作用。
 *
 *   PORT=18791 node qa/scripts/p2-server-verify.mjs
 */

import { randomUUID } from 'node:crypto';

const PORT = Number(process.env.PORT ?? 18791);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;
const RUN = randomUUID().replace(/-/g, '').slice(0, 5);
const PASSWORD = '123456';

let passed = 0;
const failures = [];

function check(cond, label, detail = '') {
  if (cond) {
    passed += 1;
    console.log(`  ✓ ${label}`);
  } else {
    failures.push(`${label}${detail ? ` — ${detail}` : ''}`);
    console.error(`  ✗ ${label}${detail ? ` — ${detail}` : ''}`);
  }
}

async function api(method, path, { token, body, rawBody } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined || rawBody !== undefined) headers['Content-Type'] = 'application/json';
  const res = await fetch(BASE + path, {
    method,
    headers,
    body: rawBody !== undefined ? rawBody : body === undefined ? undefined : JSON.stringify(body),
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
  return { status: res.status, data, text };
}

const errorCode = (res) => res.data?.error?.code;

async function login(username, password = PASSWORD) {
  const res = await api('POST', '/api/auth/login', {
    body: { username, password },
  });
  if (res.status !== 200) throw new Error(`login ${username}: ${res.status} ${res.text}`);
  return res.data;
}

async function sendViaWs(token, conversationId, content) {
  const socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  const clientId = `p2-${randomUUID()}`;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('ws timeout')), 8000);
    socket.addEventListener('open', () => {
      socket.send(JSON.stringify({ type: 'message.send', clientId, conversationId, content }));
    });
    socket.addEventListener('error', () => reject(new Error('ws error')));
    socket.addEventListener('message', (event) => {
      const msg = JSON.parse(event.data);
      if (msg.type === 'message.new' && msg.clientId === clientId) {
        clearTimeout(timer);
        socket.close(1000, 'done');
        resolve(msg.message);
      }
    });
  });
}

async function main() {
  const alice = await login('alice');
  const bob = await login('bob');

  const groupCount = async () => {
    const res = await api('GET', '/api/conversations', { token: alice.token });
    return (res.data?.conversations ?? []).filter((c) => c.type === 'group').length;
  };
  const conversationCount = async () => {
    const res = await api('GET', '/api/conversations', { token: alice.token });
    return (res.data?.conversations ?? []).length;
  };

  console.log('\n## register');
  {
    const username = `p2reg_${RUN}`;
    const beforeUsers = await api('GET', '/api/users', { token: alice.token });
    const existsBefore = (beforeUsers.data?.users ?? []).some((u) => u.username === username);

    let res = await api('POST', '/api/auth/register', {
      rawBody: `{"username":"${username}","password":"123456","nickname":"Tail"}{"extra":1}`,
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'register 尾随 JSON 文档 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );

    const afterUsers = await api('GET', '/api/users', { token: alice.token });
    const existsAfterReject = (afterUsers.data?.users ?? []).some((u) => u.username === username);
    check(!existsBefore && !existsAfterReject, '被拒绝的 register 未创建用户');

    res = await api('POST', '/api/auth/register', {
      rawBody: `{"username":"${username}g","password":"123456","nickname":"Garbage"}garbage`,
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'register 尾随垃圾字符 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );

    // 同一用户名不带尾部内容仍可注册，进一步证明前两次没有落库。
    res = await api('POST', '/api/auth/register', {
      body: { username, password: '123456', nickname: 'Tail' },
    });
    check(res.status === 201, '同一用户名合法请求仍可注册 → 201', `status=${res.status}`);
  }

  console.log('\n## login');
  {
    let res = await api('POST', '/api/auth/login', {
      rawBody: '{"username":"alice","password":"123456"}{"x":1}',
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'login 尾随 JSON 文档 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );

    res = await api('POST', '/api/auth/login', {
      rawBody: '{"username":"alice","password":"123456"}\n\t  ',
    });
    check(res.status === 200 && typeof res.data?.token === 'string', 'login 尾随空白 → 200', `status=${res.status}`);

    res = await api('POST', '/api/auth/login', { rawBody: '   \n\t ' });
    check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', '空白 body → 400 INVALID_REQUEST', `status=${res.status}`);
  }

  console.log('\n## dm');
  let dmId;
  {
    const before = await conversationCount();
    let res = await api('POST', '/api/conversations/dm', {
      token: alice.token,
      rawBody: `{"userId":${bob.user.id}}{"x":1}`,
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'dm 尾随 JSON 文档 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );
    const after = await conversationCount();
    check(after === before, '被拒绝的 dm 未创建会话', `before=${before} after=${after}`);

    res = await api('POST', '/api/conversations/dm', {
      token: alice.token,
      body: { userId: bob.user.id },
    });
    dmId = res.data?.conversation?.id;
    check(
      (res.status === 200 || res.status === 201) && dmId > 0,
      '合法 dm 仍正常 → 200/201',
      `status=${res.status}`,
    );
  }

  console.log('\n## group');
  {
    const before = await groupCount();
    let res = await api('POST', '/api/conversations/group', {
      token: alice.token,
      rawBody: `{"name":"P2 Group","memberIds":[${bob.user.id}]}{"x":1}`,
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'group 尾随 JSON 文档 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );
    const after = await groupCount();
    check(after === before, '被拒绝的 group 未创建群', `before=${before} after=${after}`);

    res = await api('POST', '/api/conversations/group', {
      token: alice.token,
      body: { name: `P2 Group ${RUN}`, memberIds: [bob.user.id] },
    });
    check(res.status === 201, '合法 group 仍正常 → 201', `status=${res.status}`);
  }

  console.log('\n## read（decodeJSON 公共 helper 的另一条路径）');
  {
    const message = await sendViaWs(alice.token, dmId, 'p2 read body test');
    let res = await api('POST', `/api/conversations/${dmId}/read`, {
      token: bob.token,
      rawBody: `{"messageId":${message.id}}{"x":1}`,
    });
    check(
      res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
      'read 尾随 JSON 文档 → 400 INVALID_REQUEST',
      `status=${res.status} code=${errorCode(res)}`,
    );
    res = await api('POST', `/api/conversations/${dmId}/read`, {
      token: bob.token,
      body: { messageId: message.id },
    });
    check(res.status === 204, '合法 read → 204', `status=${res.status}`);
  }

  console.log('\n## 其他尾随形式');
  {
    for (const [label, rawBody] of [
      ['尾随第二个空对象', '{"username":"alice","password":"123456"}{}'],
      ['尾随 null', '{"username":"alice","password":"123456"}null'],
      ['尾随数组', '{"username":"alice","password":"123456"}[1]'],
    ]) {
      const res = await api('POST', '/api/auth/login', { rawBody });
      check(
        res.status === 400 && errorCode(res) === 'INVALID_REQUEST',
        `${label} → 400 INVALID_REQUEST`,
        `status=${res.status} code=${errorCode(res)}`,
      );
    }
  }

  console.log(`\n${'-'.repeat(56)}`);
  console.log(`通过 ${passed} 项，失败 ${failures.length} 项。`);
  for (const failure of failures) console.error(`  ✗ ${failure}`);
  process.exit(failures.length === 0 ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(2);
});
