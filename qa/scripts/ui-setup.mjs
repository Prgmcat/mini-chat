#!/usr/bin/env node
/**
 * UI 冒烟前置数据：
 *  - 登录 bob / alice / carol；
 *  - 复用/创建 bob↔alice DM，创建包含 bob/alice/carol 的群；
 *  - 以 alice 的 WS 各发一条消息，制造未读；
 *  - 把 ID 写到 OUT 指定的 JSON，把 Bob token 写到 TOKEN_OUT（供恢复
 *    flutter_secure_storage 使用，不打印 token）。
 *
 * 运行：
 *   PORT=18791 OUT=<tmp>/ui-ids.json TOKEN_OUT=<tmp>/bob-token.txt \
 *     node qa/scripts/ui-setup.mjs
 */

import { randomUUID } from 'node:crypto';
import { writeFileSync } from 'node:fs';

const PORT = Number(process.env.PORT ?? 18791);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;
const OUT = process.env.OUT;
const TOKEN_OUT = process.env.TOKEN_OUT;
if (!OUT || !TOKEN_OUT) {
  console.error('OUT and TOKEN_OUT are required');
  process.exit(2);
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
  try {
    data = text ? JSON.parse(text) : null;
  } catch {
    // ignore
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
  const queue = [];
  const waiters = new Set();
  socket.addEventListener('message', (event) => {
    let msg;
    try {
      msg = JSON.parse(event.data);
    } catch {
      return;
    }
    for (const w of [...waiters]) {
      if (w.predicate(msg)) {
        waiters.delete(w);
        w.resolve(msg);
        return;
      }
    }
    queue.push(msg);
  });
  const opened = new Promise((resolve, reject) => {
    socket.addEventListener('open', resolve, { once: true });
    socket.addEventListener('error', reject, { once: true });
  });
  function waitFor(predicate, timeout = 6000) {
    const i = queue.findIndex(predicate);
    if (i >= 0) return Promise.resolve(queue.splice(i, 1)[0]);
    return new Promise((resolve, reject) => {
      const w = { predicate, resolve };
      waiters.add(w);
      setTimeout(() => {
        if (waiters.delete(w)) reject(new Error('ws wait timeout'));
      }, timeout);
    });
  }
  return { socket, opened, waitFor };
}

async function main() {
  const bob = await login('bob');
  const alice = await login('alice');
  const carol = await login('carol');

  let res = await api('POST', '/api/conversations/dm', {
    token: bob.token,
    body: { userId: alice.user.id },
  });
  if (res.status !== 200 && res.status !== 201) throw new Error(`dm: ${res.status}`);
  const dmId = res.data.conversation.id;

  res = await api('POST', '/api/conversations/group', {
    token: bob.token,
    body: { name: `QA UI 群 ${Date.now()}`, memberIds: [alice.user.id, carol.user.id] },
  });
  if (res.status !== 201) throw new Error(`group: ${res.status} ${res.text}`);
  const groupId = res.data.conversation.id;

  const ws = openSocket(alice.token);
  await ws.opened;
  await ws.waitFor((e) => e.type === 'presence.snapshot');

  async function send(conversationId, content) {
    const clientId = `ui-setup-${randomUUID()}`;
    ws.socket.send(JSON.stringify({ type: 'message.send', clientId, conversationId, content }));
    const ack = await ws.waitFor((e) => e.type === 'message.new' && e.clientId === clientId);
    return ack.message;
  }

  const dmMessage = await send(dmId, 'UI smoke: hello from Alice (DM)');
  const groupMessage = await send(groupId, 'UI smoke: hello from Alice (group)');

  ws.socket.close();

  writeFileSync(
    OUT,
    JSON.stringify(
      {
        dmId,
        groupId,
        dmMessageId: dmMessage.id,
        groupMessageId: groupMessage.id,
        bobUserId: bob.user.id,
        aliceUserId: alice.user.id,
        carolUserId: carol.user.id,
      },
      null,
      2,
    ),
  );
  writeFileSync(TOKEN_OUT, bob.token);
  console.log(
    JSON.stringify({
      dmId,
      groupId,
      dmMessageId: dmMessage.id,
      groupMessageId: groupMessage.id,
      bobUserId: bob.user.id,
      aliceUserId: alice.user.id,
      carolUserId: carol.user.id,
    }),
  );
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
