#!/usr/bin/env node
/**
 * 协议 v1.1 clientId 服务端独立复核。
 *
 * 三个阶段，由外部在两次进程启动之间切换：
 *   PHASE=seed   新库：WS 发两条同内容不同 clientId，校验 WS/REST/详情/列表
 *   PHASE=after  旧 schema（外部已 DROP COLUMN client_id）启动迁移后：
 *                旧行 clientId 为 null，新发消息 clientId 正常，数据不丢
 *   PHASE=reopen 二次启动幂等：数据与 clientId 仍正确
 *
 *   PHASE=seed PORT=18791 STATE=<tmp>/v11-state.json node qa/scripts/v11-server-verify.mjs
 */

import { randomUUID } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const PORT = Number(process.env.PORT ?? 18791);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;
const STATE = process.env.STATE;
const PHASE = process.env.PHASE ?? 'seed';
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

function openSocket(token) {
  const socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  const closed = new Promise((resolve) => socket.addEventListener('close', resolve, { once: true }));
  const queue = [];
  const waiters = new Set();
  socket.addEventListener('message', (event) => {
    let msg;
    try {
      msg = JSON.parse(event.data);
    } catch {
      return;
    }
    for (const waiter of [...waiters]) {
      if (waiter.predicate(msg)) {
        waiters.delete(waiter);
        clearTimeout(waiter.timer);
        waiter.resolve(msg);
        return;
      }
    }
    queue.push(msg);
  });
  const opened = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('ws open timeout')), 8000);
    socket.addEventListener(
      'open',
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
    socket.addEventListener('error', () => reject(new Error('ws error')), { once: true });
  });
  function waitFor(predicate, timeout = 8000) {
    const index = queue.findIndex(predicate);
    if (index >= 0) return Promise.resolve(queue.splice(index, 1)[0]);
    return new Promise((resolve, reject) => {
      const waiter = { predicate, resolve };
      waiter.timer = setTimeout(() => {
        waiters.delete(waiter);
        reject(new Error('ws wait timeout'));
      }, timeout);
      waiters.add(waiter);
    });
  }
  return { socket, opened, waitFor, closed };
}

async function closeSocket(ws) {
  try {
    const socket = ws.socket;
    if (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING) {
      socket.close(1000, 'done');
    }
  } catch {
    // ignore
  }
  await Promise.race([ws.closed, new Promise((resolve) => setTimeout(resolve, 1000))]);
}

function expectedNullClientId(messages, label) {
  let ok = true;
  for (const [index, message] of messages.entries()) {
    const hasKey = Object.prototype.hasOwnProperty.call(message, 'clientId');
    if (!hasKey || message.clientId !== null) {
      ok = false;
      check(false, `${label}[${index}] clientId 为 null`, JSON.stringify(message));
    }
  }
  if (ok) check(true, `${label} 全部包含 "clientId": null`);
  return ok;
}

async function sendAndCollect(wsSender, wsReceiver, conversationId, content, clientId) {
  wsSender.socket.send(JSON.stringify({ type: 'message.send', clientId, conversationId, content }));
  const senderEvent = await wsSender.waitFor(
    (e) => e.type === 'message.new' && e.clientId === clientId,
  );
  const receiverEvent = await wsReceiver.waitFor(
    (e) => e.type === 'message.new' && e.clientId === clientId,
  );
  return { senderEvent, receiverEvent };
}

async function seedPhase() {
  const alice = await login('alice');
  const bob = await login('bob');

  let res = await api('POST', '/api/conversations/dm', {
    token: alice.token,
    body: { userId: bob.user.id },
  });
  check(res.status === 200 || res.status === 201, '创建/复用 DM', `status=${res.status}`);
  const dmId = res.data.conversation.id;

  const wsA = openSocket(alice.token);
  const wsB = openSocket(bob.token);
  await wsA.opened;
  await wsB.opened;
  await wsA.waitFor((e) => e.type === 'presence.snapshot');
  await wsB.waitFor((e) => e.type === 'presence.snapshot');

  const c1 = `v11-a-${randomUUID()}`;
  const c2 = `v11-b-${randomUUID()}`;
  const content = 'same text v1.1';
  const first = await sendAndCollect(wsA, wsB, dmId, content, c1);
  const second = await sendAndCollect(wsA, wsB, dmId, content, c2);

  for (const [label, events, clientId] of [
    ['第一条发送方', first.senderEvent, c1],
    ['第一条接收方', first.receiverEvent, c1],
    ['第二条发送方', second.senderEvent, c2],
    ['第二条接收方', second.receiverEvent, c2],
  ]) {
    check(events.clientId === clientId, `${label} 顶层 clientId 正确`, events.clientId);
    check(
      events.message?.clientId === clientId,
      `${label} message.clientId 正确`,
      JSON.stringify(events.message?.clientId),
    );
  }
  check(
    first.senderEvent.message.id !== second.senderEvent.message.id,
    '同内容不同 clientId 的消息 id 不同',
    `${first.senderEvent.message.id} vs ${second.senderEvent.message.id}`,
  );

  res = await api('GET', `/api/conversations/${dmId}/messages`, { token: bob.token });
  const history = res.data?.messages ?? [];
  check(res.status === 200 && history.length === 2, 'REST 历史返回两条', `len=${history.length}`);
  check(
    history[0]?.content === content && history[1]?.content === content,
    '两条历史内容相同',
  );
  check(
    history[0]?.clientId === c1 && history[1]?.clientId === c2,
    '历史 clientId 与发送值一致且可区分',
    `${history[0]?.clientId},${history[1]?.clientId}`,
  );
  check(
    history[0]?.id === first.senderEvent.message.id &&
      history[1]?.id === second.senderEvent.message.id,
    '历史顺序与 WS 消息 id 一致',
  );

  res = await api('GET', `/api/conversations/${dmId}`, { token: alice.token });
  check(
    res.data?.conversation?.lastMessage?.clientId === c2,
    '会话详情 lastMessage.clientId 为第二条',
    JSON.stringify(res.data?.conversation?.lastMessage),
  );
  res = await api('GET', '/api/conversations', { token: alice.token });
  const listed = (res.data?.conversations ?? []).find((c) => c.id === dmId);
  check(
    listed?.lastMessage?.clientId === c2,
    '会话列表 lastMessage.clientId 为第二条',
    JSON.stringify(listed?.lastMessage),
  );

  writeFileSync(
    STATE,
    JSON.stringify(
      {
        dmId,
        c1,
        c2,
        content,
        messageIds: [history[0].id, history[1].id],
      },
      null,
      2,
    ),
  );

  await closeSocket(wsA);
  await closeSocket(wsB);
}

async function afterPhase() {
  const state = JSON.parse(readFileSync(STATE, 'utf8'));
  const alice = await login('alice');
  const bob = await login('bob');

  let res = await api('GET', `/api/conversations/${state.dmId}/messages`, { token: bob.token });
  let history = res.data?.messages ?? [];
  check(res.status === 200, '迁移后历史可读', `status=${res.status}`);
  check(history.length === 2, '迁移后旧消息数量不变', `len=${history.length}`);
  check(
    history[0]?.id === state.messageIds[0] && history[1]?.id === state.messageIds[1],
    '迁移后旧消息 id 不变',
  );
  expectedNullClientId(history, '旧历史');

  res = await api('GET', `/api/conversations/${state.dmId}`, { token: alice.token });
  const last = res.data?.conversation?.lastMessage;
  check(last?.id === state.messageIds[1], '迁移后会话 lastMessage id 不变');
  check(
    Object.prototype.hasOwnProperty.call(last ?? {}, 'clientId') && last?.clientId === null,
    '迁移后会话 lastMessage 序列化 clientId=null',
    JSON.stringify(last),
  );
  res = await api('GET', '/api/conversations', { token: alice.token });
  const listed = (res.data?.conversations ?? []).find((c) => c.id === state.dmId);
  check(
    Object.prototype.hasOwnProperty.call(listed?.lastMessage ?? {}, 'clientId') &&
      listed?.lastMessage?.clientId === null,
    '迁移后会话列表 lastMessage clientId=null',
    JSON.stringify(listed?.lastMessage),
  );

  const wsA = openSocket(alice.token);
  const wsB = openSocket(bob.token);
  await wsA.opened;
  await wsB.opened;
  await wsA.waitFor((e) => e.type === 'presence.snapshot');
  await wsB.waitFor((e) => e.type === 'presence.snapshot');

  const c3 = `v11-post-${randomUUID()}`;
  const sent = await sendAndCollect(wsA, wsB, state.dmId, 'post migration message', c3);
  check(sent.senderEvent.message?.clientId === c3, '迁移后 WS message.clientId 正常');
  check(sent.senderEvent.clientId === c3, '迁移后 WS 顶层 clientId 正常');

  res = await api('GET', `/api/conversations/${state.dmId}/messages`, { token: bob.token });
  history = res.data?.messages ?? [];
  check(history.length === 3, '迁移后新消息落库', `len=${history.length}`);
  expectedNullClientId(history.slice(0, 2), '迁移后旧历史');
  check(
    history[2]?.clientId === c3 && history[2]?.content === 'post migration message',
    '新消息 clientId/content 正确',
    JSON.stringify(history[2]),
  );
  check(
    history[2]?.id === sent.senderEvent.message.id,
    '新消息 id 与 WS 一致',
  );

  res = await api('GET', `/api/conversations/${state.dmId}`, { token: alice.token });
  check(
    res.data?.conversation?.lastMessage?.clientId === c3,
    '迁移后会话 lastMessage 更新为新 clientId',
  );

  state.c3 = c3;
  state.postMessageId = history[2].id;
  writeFileSync(STATE, JSON.stringify(state, null, 2));
  await closeSocket(wsA);
  await closeSocket(wsB);
}

async function reopenPhase() {
  const state = JSON.parse(readFileSync(STATE, 'utf8'));
  const alice = await login('alice');

  const res = await api('GET', `/api/conversations/${state.dmId}/messages`, { token: alice.token });
  const history = res.data?.messages ?? [];
  check(res.status === 200, '二次启动后历史可读');
  check(history.length === 3, '二次启动后消息数量仍为 3', `len=${history.length}`);
  check(
    history[0]?.id === state.messageIds[0] &&
      history[1]?.id === state.messageIds[1] &&
      history[2]?.id === state.postMessageId,
    '二次启动后消息 id 稳定',
  );
  expectedNullClientId(history.slice(0, 2), '二次启动旧历史');
  check(
    history[2]?.clientId === state.c3,
    '二次启动后新消息 clientId 仍保留',
    JSON.stringify(history[2]?.clientId),
  );

  const conv = await api('GET', `/api/conversations/${state.dmId}`, { token: alice.token });
  check(
    conv.data?.conversation?.lastMessage?.clientId === state.c3,
    '二次启动后 lastMessage.clientId 仍正确',
  );

  const created = await api('POST', '/api/conversations/dm', {
    token: alice.token,
    body: { userId: (await login('bob')).user.id },
  });
  check(
    (created.status === 200 || created.status === 201) &&
      created.data?.conversation?.id === state.dmId,
    '二次启动后写入/读取仍正常',
    `status=${created.status}`,
  );
}

async function main() {
  console.log(`\n## phase=${PHASE}`);
  if (PHASE === 'seed') await seedPhase();
  else if (PHASE === 'after') await afterPhase();
  else if (PHASE === 'reopen') await reopenPhase();
  else throw new Error(`unknown phase ${PHASE}`);

  console.log(`\n${'-'.repeat(56)}`);
  console.log(`通过 ${passed} 项，失败 ${failures.length} 项。`);
  for (const failure of failures) console.error(`  ✗ ${failure}`);
  // Let undici/WebSocket handles settle before exit; immediate exit can trip a
  // libuv assertion on Windows with Node 24.
  await new Promise((resolve) => setTimeout(resolve, 300));
  process.exit(failures.length === 0 ? 0 : 1);
}

main().catch((error) => {
  console.error(error);
  process.exit(2);
});
