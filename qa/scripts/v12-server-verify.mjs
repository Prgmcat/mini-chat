#!/usr/bin/env node
/**
 * 协议 v1.2 幂等实测。
 *
 * PHASE=live   干净库：同 key 重发、同内容不同 key、不同发送者同 key、
 *              跨会话复用、发送方多连接确认、其他成员只广播一次；
 *              变体：同 key 不同内容应返回已存内容。
 * PHASE=legacy 旧库含重复 (sender_id, client_id)：索引被跳过，应用层幂等仍生效。
 *
 *   PHASE=live PORT=18791 STATE=<tmp>/v12-state.json node qa/scripts/v12-server-verify.mjs
 */

import { randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const PORT = Number(process.env.PORT ?? 18791);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;
const STATE = process.env.STATE;
const PHASE = process.env.PHASE ?? 'live';
if (!STATE) {
  console.error('STATE is required');
  process.exit(2);
}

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

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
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
  return { status: res.status, data, text };
}

async function login(username) {
  const res = await api('POST', '/api/auth/login', {
    body: { username, password: '123456' },
  });
  if (res.status !== 200) throw new Error(`login ${username}: ${res.status} ${res.text}`);
  return res.data;
}

function openSocket(token, label) {
  const socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  const events = [];
  const waiters = new Set();
  const closed = new Promise((resolve) => socket.addEventListener('close', resolve, { once: true }));
  socket.addEventListener('message', (event) => {
    let msg;
    try {
      msg = JSON.parse(event.data);
    } catch {
      return;
    }
    events.push(msg);
    for (const waiter of [...waiters]) {
      if (waiter.predicate(msg)) {
        waiters.delete(waiter);
        clearTimeout(waiter.timer);
        waiter.resolve(msg);
      }
    }
  });
  const opened = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`${label} open timeout`)), 8000);
    socket.addEventListener(
      'open',
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
    socket.addEventListener('error', () => reject(new Error(`${label} ws error`)), { once: true });
  });
  function waitFor(predicate, labelText, timeout = 8000) {
    const found = events.find(predicate);
    if (found) return Promise.resolve(found);
    return new Promise((resolve, reject) => {
      const waiter = { predicate, resolve };
      waiter.timer = setTimeout(() => {
        waiters.delete(waiter);
        reject(new Error(`${label} timeout: ${labelText}`));
      }, timeout);
      waiters.add(waiter);
    });
  }
  function messages(clientId) {
    return events.filter((e) => e.type === 'message.new' && e.clientId === clientId);
  }
  function errors(clientId) {
    return events.filter((e) => e.type === 'error' && e.clientId === clientId);
  }
  async function waitMessageCount(clientId, count, timeout = 8000) {
    const deadline = Date.now() + timeout;
    while (Date.now() < deadline) {
      const list = messages(clientId);
      if (list.length >= count) return list;
      await new Promise((resolve) => setTimeout(resolve, 30));
    }
    throw new Error(`${label} timeout: expected ${count} message.new for ${clientId}`);
  }
  async function close() {
    try {
      if (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING) {
        socket.close(1000, 'done');
      }
    } catch {
      // ignore
    }
    await Promise.race([closed, new Promise((resolve) => setTimeout(resolve, 1000))]);
  }
  return { socket, opened, waitFor, messages, errors, waitMessageCount, close };
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function send(socket, conversationId, clientId, content) {
  socket.socket.send(
    JSON.stringify({ type: 'message.send', clientId, conversationId, content }),
  );
}

async function livePhase() {
  const alice = await login('alice');
  const bob = await login('bob');
  const carol = await login('carol');

  let res = await api('POST', '/api/conversations/group', {
    token: alice.token,
    body: { name: `v12 group ${Date.now()}`, memberIds: [bob.user.id, carol.user.id] },
  });
  check(res.status === 201, '创建 alice/bob/carol 群', `status=${res.status}`);
  const groupId = res.data.conversation.id;

  res = await api('POST', '/api/conversations/dm', {
    token: alice.token,
    body: { userId: carol.user.id },
  });
  check(res.status === 200 || res.status === 201, '创建 alice-carol DM', `status=${res.status}`);
  const dmACId = res.data.conversation.id;

  const a1 = openSocket(alice.token, 'alice#1');
  const a2 = openSocket(alice.token, 'alice#2');
  const b = openSocket(bob.token, 'bob');
  const c = openSocket(carol.token, 'carol');
  await Promise.all([a1.opened, a2.opened, b.opened, c.opened]);
  await Promise.all([
    a1.waitFor((e) => e.type === 'presence.snapshot', 'a1 snapshot'),
    a2.waitFor((e) => e.type === 'presence.snapshot', 'a2 snapshot'),
    b.waitFor((e) => e.type === 'presence.snapshot', 'b snapshot'),
    c.waitFor((e) => e.type === 'presence.snapshot', 'c snapshot'),
  ]);

  const x = `v12-x-${randomUUID()}`;
  const y = `v12-y-${randomUUID()}`;
  const s = `v12-s-${randomUUID()}`;
  const contentX = 'hello idempotent';
  const contentY = 'same content different key';
  const contentS = 'shared key content';

  console.log('## 同一会话、同一 clientId 连发两次');
  send(a1, groupId, x, contentX);
  const firstA1 = await a1.waitFor(
    (e) => e.type === 'message.new' && e.clientId === x,
    'a1 first ack',
  );
  await Promise.all([
    a1.waitMessageCount(x, 1),
    a2.waitMessageCount(x, 1),
    b.waitMessageCount(x, 1),
    c.waitMessageCount(x, 1),
  ]);
  const firstId = firstA1.message.id;
  check(
    [a1, a2, b, c].every((sock) => sock.messages(x)[0]?.message?.id === firstId),
    '首次发送四个连接收到同一 message id',
  );

  send(a1, groupId, x, contentX); // retry
  await Promise.all([a1.waitMessageCount(x, 2), a2.waitMessageCount(x, 2)]);
  check(
    a1.messages(x)[1]?.message?.id === firstId && a2.messages(x)[1]?.message?.id === firstId,
    '重试后两个发送者连接收到同一 id 的第二次确认',
  );
  await sleep(900);
  check(b.messages(x).length === 1, '其他成员 bob 只收到一次广播', `count=${b.messages(x).length}`);
  check(c.messages(x).length === 1, '其他成员 carol 只收到一次广播', `count=${c.messages(x).length}`);
  check(
    a1.messages(x).length === 2 && a2.messages(x).length === 2,
    '两个发送者连接都收到两次 message.new',
    `a1=${a1.messages(x).length} a2=${a2.messages(x).length}`,
  );

  res = await api('GET', `/api/conversations/${groupId}/messages`, { token: alice.token });
  let history = res.data?.messages ?? [];
  check(
    history.length === 1 && history[0].id === firstId && history[0].clientId === x,
    '数据库中同一 key 只有一条记录',
    `len=${history.length}`,
  );

  console.log('## 相同内容、不同 clientId');
  send(a1, groupId, y, contentX);
  await Promise.all([a1.waitMessageCount(y, 1), a2.waitMessageCount(y, 1), b.waitMessageCount(y, 1), c.waitMessageCount(y, 1)]);
  res = await api('GET', `/api/conversations/${groupId}/messages`, { token: alice.token });
  history = res.data?.messages ?? [];
  const xRow = history.find((m) => m.clientId === x);
  const yRow = history.find((m) => m.clientId === y);
  check(history.length === 2 && xRow && yRow && xRow.id !== yRow.id, '不同 clientId 落库两条且 id 不同', `len=${history.length}`);
  check(xRow?.content === contentX && yRow?.content === contentX, '两条内容相同、clientId 可区分');

  console.log('## 不同发送者使用相同 clientId');
  send(a1, groupId, s, contentS);
  await Promise.all([a1.waitMessageCount(s, 1), b.waitMessageCount(s, 1), c.waitMessageCount(s, 1)]);
  await sleep(200);
  send(b, groupId, s, contentS);
  await Promise.all([a1.waitMessageCount(s, 2), a2.waitMessageCount(s, 2), b.waitMessageCount(s, 2), c.waitMessageCount(s, 2)]);
  res = await api('GET', `/api/conversations/${groupId}/messages`, { token: alice.token });
  history = res.data?.messages ?? [];
  const sRows = history.filter((m) => m.clientId === s);
  check(
    sRows.length === 2 && new Set(sRows.map((m) => m.senderId)).size === 2 && sRows[0].id !== sRows[1].id,
    '不同发送者相同 clientId 落库两条，sender 不同、id 不同',
    JSON.stringify(sRows.map((m) => [m.id, m.senderId])),
  );

  console.log('## 同一 clientId 跨会话复用');
  const xBefore = history.filter((m) => m.clientId === x).length;
  send(a1, dmACId, x, 'cross conversation attempt');
  const crossErr = await a1.waitFor(
    (e) => e.type === 'error' && e.clientId === x,
    'cross conversation error',
  );
  check(
    crossErr.code === 'INVALID_REQUEST',
    '跨会话复用 → error INVALID_REQUEST',
    JSON.stringify(crossErr),
  );
  await sleep(600);
  res = await api('GET', `/api/conversations/${dmACId}/messages`, { token: alice.token });
  check((res.data?.messages ?? []).length === 0, '跨会话复用未落库');
  check(
    a1.messages(x).length === 2 && b.messages(x).length === 1 && c.messages(x).length === 1,
    '跨会话失败未向任何成员广播 message.new',
    `a1=${a1.messages(x).length} b=${b.messages(x).length} c=${c.messages(x).length}`,
  );
  res = await api('GET', `/api/conversations/${groupId}/messages`, { token: alice.token });
  history = res.data?.messages ?? [];
  check(history.filter((m) => m.clientId === x).length === xBefore, '群内原消息数量不变');

  console.log('## 同 key 不同内容（首写生效）');
  send(a1, groupId, x, 'different content retry');
  await Promise.all([a1.waitMessageCount(x, 3), a2.waitMessageCount(x, 3)]);
  const third = a1.messages(x)[2];
  check(third.message.id === firstId, '重试不同内容返回同一 message id');
  check(third.message.content === contentX, '首写内容生效，重试内容未覆盖', JSON.stringify(third.message.content));
  await sleep(600);
  check(b.messages(x).length === 1 && c.messages(x).length === 1, '同 key 重试仍未向其他成员广播');
  res = await api('GET', `/api/conversations/${groupId}/messages`, { token: alice.token });
  history = res.data?.messages ?? [];
  check(history.length === 4, '同 key 不同内容未新增记录（群内 4 条）', `len=${history.length}`);

  writeFileSync(
    STATE,
    JSON.stringify(
      {
        groupId,
        dmACId,
        x,
        y,
        s,
        firstId,
        historyIds: history.map((m) => m.id),
        contents: { x: contentX, y: contentY, s: contentS },
        userIds: { alice: alice.user.id, bob: bob.user.id, carol: carol.user.id },
      },
      null,
      2,
    ),
  );

  await Promise.all([a1.close(), a2.close(), b.close(), c.close()]);
}

async function legacyPhase() {
  const state = JSON.parse(readFileSync(STATE, 'utf8'));
  const alice = await login('alice');
  const a1 = openSocket(alice.token, 'alice');
  await a1.opened;
  await a1.waitFor((e) => e.type === 'presence.snapshot', 'snapshot');

  const before = await api('GET', `/api/conversations/${state.groupId}/messages?limit=100`, { token: alice.token });
  const beforeCount = (before.data?.messages ?? []).length;

  send(a1, state.groupId, state.x, 'legacy duplicate retry');
  const ack = await a1.waitFor(
    (e) => e.type === 'message.new' && e.clientId === state.x,
    'legacy retry ack',
  );
  check(ack.message.id === state.firstId, '旧库重复时应用层幂等返回最早消息 id', `${ack.message.id} vs ${state.firstId}`);
  check(ack.message.content === state.contents.x, '返回最早消息内容（首写生效）', ack.message.content);
  await sleep(300);

  const after = await api('GET', `/api/conversations/${state.groupId}/messages?limit=100`, { token: alice.token });
  const afterCount = (after.data?.messages ?? []).length;
  check(afterCount === beforeCount, '旧库重试未新增记录', `before=${beforeCount} after=${afterCount}`);
  check(beforeCount >= 5, '旧库重复行仍在（数据未被删除）', `count=${beforeCount}`);
  await a1.close();
}

async function main() {
  console.log(`\n## phase=${PHASE}`);
  if (PHASE === 'live') await livePhase();
  else if (PHASE === 'legacy') await legacyPhase();
  else throw new Error(`unknown phase ${PHASE}`);

  console.log(`\n${'-'.repeat(56)}`);
  console.log(`通过 ${passed} 项，失败 ${failures.length} 项。`);
  for (const failure of failures) console.error(`  ✗ ${failure}`);
  await sleep(300);
  process.exit(failures.length === 0 ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(2);
});
