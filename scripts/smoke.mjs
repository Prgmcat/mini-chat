#!/usr/bin/env node
/**
 * mini-chat 核心链路冒烟测试：真实 HTTP + WebSocket。
 *
 * 前置条件：
 *   1. 后端已启动（默认 http://127.0.0.1:8787）；
 *   2. 已执行 `go run ./cmd/seed` 创建演示账号 alice / bob / carol（密码 123456）。
 *
 * 运行：
 *   node scripts/smoke.mjs
 *   BASE_URL=http://127.0.0.1:8787 node scripts/smoke.mjs
 *
 * 需要 Node.js >= 22（内置 fetch 与 WebSocket，无需安装依赖）。
 */

import { randomUUID } from 'node:crypto';

const BASE = (process.env.BASE_URL ?? 'http://127.0.0.1:8787').replace(/\/+$/, '');
const WS_BASE = `${BASE.replace(/^http/i, 'ws')}/ws`;
const PASSWORD = '123456';
const TIMEOUT = Number(process.env.SMOKE_TIMEOUT ?? 5000);

if (typeof fetch !== 'function' || typeof WebSocket !== 'function') {
  console.error('需要 Node.js >= 22（内置 fetch 与 WebSocket）。');
  process.exit(2);
}

let passed = 0;
const failures = [];

function section(name) {
  console.log(`\n${name}`);
}

function check(condition, label, detail = '') {
  if (condition) {
    passed += 1;
    console.log(`  ✓ ${label}`);
  } else {
    failures.push(label);
    console.error(`  ✗ ${label}${detail ? ` — ${detail}` : ''}`);
  }
}

function errorCode(res) {
  return res?.data?.error?.code;
}

async function api(method, path, { token, body } = {}) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(BASE + path, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      // 非 JSON 响应（例如 204）保持为 null。
    }
  }
  return { status: response.status, data, text };
}

async function login(username) {
  const res = await api('POST', '/api/auth/login', {
    body: { username, password: PASSWORD },
  });
  if (res.status !== 200 || !res.data?.token) {
    throw new Error(`登录 ${username} 失败：HTTP ${res.status} ${res.text}`);
  }
  return res.data;
}

/** 打开一条 WS 连接，并提供按断言等待事件的能力。 */
function openSocket(token) {
  const socket = new WebSocket(`${WS_BASE}?token=${encodeURIComponent(token)}`);
  const queue = [];
  const waiters = new Set();
  const closed = new Promise((resolve) => {
    socket.addEventListener('close', resolve, { once: true });
  });

  socket.addEventListener('error', () => {
    // 连接失败由 opened / waitFor 的超时暴露；这里避免未处理的 error 事件。
  });

  socket.addEventListener('message', (event) => {
    let message;
    try {
      message = JSON.parse(typeof event.data === 'string' ? event.data : '');
    } catch {
      return;
    }
    for (const waiter of [...waiters]) {
      if (waiter.predicate(message)) {
        waiters.delete(waiter);
        waiter.resolve(message);
        return;
      }
    }
    queue.push(message);
  });

  const opened = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('WebSocket 连接超时')), TIMEOUT);
    socket.addEventListener(
      'open',
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
    socket.addEventListener(
      'error',
      () => {
        clearTimeout(timer);
        reject(new Error('WebSocket 连接失败（后端是否已启动？）'));
      },
      { once: true },
    );
  });

  function waitFor(predicate, label = 'WS 事件') {
    const index = queue.findIndex(predicate);
    if (index >= 0) {
      return Promise.resolve(queue.splice(index, 1)[0]);
    }
    return new Promise((resolve, reject) => {
      const waiter = {
        predicate,
        resolve: (message) => {
          clearTimeout(timer);
          resolve(message);
        },
      };
      const timer = setTimeout(() => {
        waiters.delete(waiter);
        reject(new Error(`等待超时：${label}`));
      }, TIMEOUT);
      waiters.add(waiter);
    });
  }

  function send(payload) {
    socket.send(JSON.stringify(payload));
  }

  async function close() {
    try {
      if (socket.readyState === WebSocket.CONNECTING || socket.readyState === WebSocket.OPEN) {
        socket.close(1000, 'smoke done');
      }
      await Promise.race([closed, new Promise((resolve) => setTimeout(resolve, 1000))]);
    } catch {
      // 已关闭或关闭失败都无需处理。
    }
  }

  return { socket, opened, waitFor, send, close };
}

function isPresence(event, userId, online) {
  return (
    event.type === 'presence.changed' &&
    event.userId === userId &&
    event.online === online
  );
}

function isNewMessage(event, clientId) {
  return event.type === 'message.new' && event.clientId === clientId;
}

function ascendingIds(messages) {
  return messages.every((message, index) => index === 0 || messages[index - 1].id < message.id);
}

async function unauthorizedCloseCode() {
  const socket = new WebSocket(`${WS_BASE}?token=not-a-valid-token`);
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('无效 token 的 WS 未在超时内关闭')), TIMEOUT);
    socket.addEventListener(
      'close',
      (event) => {
        clearTimeout(timer);
        resolve(event.code);
      },
      { once: true },
    );
    socket.addEventListener('error', () => {
      // 服务端会先完成升级再以 4001 关闭；这里只等待 close。
    });
  });
}

const sockets = [];

async function run() {
  section('健康检查');
  {
    const res = await api('GET', '/health');
    check(res.status === 200 && res.data?.ok === true, 'GET /health → 200 {ok:true}');
  }

  section('认证');
  const alice = await login('alice');
  const bob = await login('bob');
  const carol = await login('carol');
  check(
    alice.user.username === 'alice' && alice.user.nickname === 'Alice',
    '演示账号 alice 登录成功',
  );
  {
    const badPassword = await api('POST', '/api/auth/login', {
      body: { username: 'alice', password: 'wrong-password' },
    });
    check(
      badPassword.status === 401 && errorCode(badPassword) === 'INVALID_CREDENTIALS',
      '错误密码 → 401 INVALID_CREDENTIALS',
    );

    const noToken = await api('GET', '/api/me');
    check(
      noToken.status === 401 && errorCode(noToken) === 'UNAUTHORIZED',
      '无 token → 401 UNAUTHORIZED',
    );

    const me = await api('GET', '/api/me', { token: alice.token });
    check(
      me.status === 200 && me.data?.user?.id === alice.user.id,
      'GET /api/me 返回当前用户',
    );
  }

  section('用户列表');
  {
    const res = await api('GET', '/api/users', { token: alice.token });
    const users = res.data?.users ?? [];
    const ids = users.map((user) => user.id);
    check(res.status === 200, 'GET /api/users → 200');
    check(
      !ids.includes(alice.user.id) &&
        ids.includes(bob.user.id) &&
        ids.includes(carol.user.id),
      '列表排除自己且包含 bob / carol',
    );
    check(ascendingIds(users), '用户按 id 升序');
  }

  section('私聊创建与幂等');
  let dmId;
  {
    const first = await api('POST', '/api/conversations/dm', {
      token: alice.token,
      body: { userId: bob.user.id },
    });
    dmId = first.data?.conversation?.id;
    // 新库返回 201；在同一数据库上重复运行时复用已有 DM，返回 200。
    check(
      (first.status === 201 || first.status === 200) &&
        first.data?.conversation?.type === 'dm',
      `创建 / 复用 DM → ${first.status}`,
    );
    check(
      first.data?.conversation?.name === null &&
        first.data?.conversation?.members?.length === 2,
      'DM name 为 null 且成员数为 2',
    );

    const second = await api('POST', '/api/conversations/dm', {
      token: alice.token,
      body: { userId: bob.user.id },
    });
    check(
      second.status === 200 && second.data?.conversation?.id === dmId,
      '重复创建 DM 复用同一会话 → 200',
    );

    const self = await api('POST', '/api/conversations/dm', {
      token: alice.token,
      body: { userId: alice.user.id },
    });
    check(self.status === 400 && errorCode(self) === 'INVALID_REQUEST', '与自己建 DM → 400');
  }

  section('WebSocket 连接与在线快照');
  const wsAlice = openSocket(alice.token);
  const wsBob = openSocket(bob.token);
  sockets.push(wsAlice, wsBob);
  await wsAlice.opened;
  {
    const snapshot = await wsAlice.waitFor(
      (event) => event.type === 'presence.snapshot',
      'alice presence.snapshot',
    );
    check(
      snapshot.userIds.includes(alice.user.id),
      'presence.snapshot 由服务端立即下发且包含当前用户',
    );
  }
  await wsBob.opened;
  {
    const snapshot = await wsBob.waitFor(
      (event) => event.type === 'presence.snapshot',
      'bob presence.snapshot',
    );
    check(
      snapshot.userIds.includes(alice.user.id) && snapshot.userIds.includes(bob.user.id),
      'bob 的快照包含 alice 与 bob',
    );
    await wsAlice.waitFor(
      (event) => isPresence(event, bob.user.id, true),
      'alice 收到 bob 上线',
    );
    check(true, 'presence.changed 广播 bob 上线');
  }

  const wsCarol = openSocket(carol.token);
  sockets.push(wsCarol);
  await wsCarol.opened;
  await wsAlice.waitFor(
    (event) => isPresence(event, carol.user.id, true),
    'alice 收到 carol 上线',
  );
  await wsBob.waitFor(
    (event) => isPresence(event, carol.user.id, true),
    'bob 收到 carol 上线',
  );
  check(true, '第三个用户上线时其他连接收到 presence.changed');

  section('实时收发消息');
  let firstMessageId;
  {
    const clientId = `smoke-dm-${randomUUID()}`;
    const content = `smoke hello ${new Date().toISOString()}`;
    wsAlice.send({
      type: 'message.send',
      clientId,
      conversationId: dmId,
      content,
    });

    const ack = await wsAlice.waitFor(
      (event) => isNewMessage(event, clientId),
      'alice 收到自己的 message.new',
    );
    const received = await wsBob.waitFor(
      (event) => isNewMessage(event, clientId),
      'bob 收到 message.new',
    );
    firstMessageId = ack.message.id;

    check(ack.message.id === received.message.id, '发送方确认与接收方消息 id 一致');
    check(
      received.message.conversationId === dmId &&
        received.message.senderId === alice.user.id &&
        received.message.senderNickname === 'Alice' &&
        received.message.type === 'text' &&
        received.message.content === content,
      'message.new 字段与协议一致',
    );
    check(
      /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(received.message.createdAt),
      'createdAt 为 ISO 8601 UTC 毫秒格式',
    );
  }

  section('未读与已读');
  {
    const bobConversations = await api('GET', '/api/conversations', { token: bob.token });
    const bobDm = bobConversations.data?.conversations?.find((item) => item.id === dmId);
    check(bobDm?.unreadCount === 1, '接收方未读数为 1');

    const aliceConversations = await api('GET', '/api/conversations', {
      token: alice.token,
    });
    const aliceDm = aliceConversations.data?.conversations?.find((item) => item.id === dmId);
    check(aliceDm?.unreadCount === 0, '自己发送的消息不计未读');

    const read = await api('POST', `/api/conversations/${dmId}/read`, {
      token: bob.token,
      body: { messageId: firstMessageId },
    });
    check(read.status === 204, 'POST .../read → 204');

    const afterRead = await api('GET', '/api/conversations', { token: bob.token });
    const bobDmAfter = afterRead.data?.conversations?.find((item) => item.id === dmId);
    check(bobDmAfter?.unreadCount === 0, '已读上报后未读清零');
  }

  section('历史分页');
  {
    for (let index = 1; index <= 35; index += 1) {
      const clientId = `smoke-page-${index}-${randomUUID()}`;
      wsBob.send({
        type: 'message.send',
        clientId,
        conversationId: dmId,
        content: `page-${index}`,
      });
      await wsBob.waitFor(
        (event) => isNewMessage(event, clientId),
        `bob 确认 page-${index}`,
      );
    }

    const latest = await api('GET', `/api/conversations/${dmId}/messages?limit=30`, {
      token: alice.token,
    });
    const latestMessages = latest.data?.messages ?? [];
    check(
      latest.status === 200 && latestMessages.length === 30 && latest.data?.hasMore === true,
      '最新一页返回 30 条且 hasMore=true',
    );
    check(ascendingIds(latestMessages), '消息按 id 升序返回');
    check(
      latestMessages.at(-1)?.content === 'page-35',
      '最新一页最后一条为刚发送的消息',
    );

    const beforeId = latestMessages[0]?.id;
    const older = await api(
      'GET',
      `/api/conversations/${dmId}/messages?limit=30&beforeId=${beforeId}`,
      { token: alice.token },
    );
    const olderMessages = older.data?.messages ?? [];
    check(
      older.status === 200 && olderMessages.length > 0,
      'beforeId 返回更早的历史消息',
    );
    check(
      olderMessages.every((message) => message.id < beforeId) && ascendingIds(olderMessages),
      'beforeId 严格小于边界且仍按 id 升序',
    );

    const invalidLimit = await api(
      'GET',
      `/api/conversations/${dmId}/messages?limit=0`,
      { token: alice.token },
    );
    check(
      invalidLimit.status === 400 && errorCode(invalidLimit) === 'INVALID_REQUEST',
      '非法 limit → 400 INVALID_REQUEST',
    );

    const nonMember = await api('GET', `/api/conversations/${dmId}/messages`, {
      token: carol.token,
    });
    check(
      nonMember.status === 404 && errorCode(nonMember) === 'NOT_FOUND',
      '非成员读取历史 → 404 NOT_FOUND',
    );
  }

  section('群聊');
  let groupId;
  let groupMessageId;
  {
    const groupName = `smoke group ${Date.now()}`;
    const created = await api('POST', '/api/conversations/group', {
      token: alice.token,
      body: { name: groupName, memberIds: [bob.user.id, carol.user.id] },
    });
    const group = created.data?.conversation;
    groupId = group?.id;
    check(created.status === 201 && group?.type === 'group', '创建群聊 → 201');
    check(
      group?.name === groupName &&
        group?.members?.length === 3 &&
        group.members.some((member) => member.id === alice.user.id),
      '创建者自动入群且成员正确',
    );

    const clientId = `smoke-group-${randomUUID()}`;
    wsAlice.send({
      type: 'message.send',
      clientId,
      conversationId: groupId,
      content: 'hello group',
    });
    const ack = await wsAlice.waitFor(
      (event) => isNewMessage(event, clientId),
      'alice 群消息确认',
    );
    groupMessageId = ack.message.id;
    const bobMessage = await wsBob.waitFor(
      (event) => isNewMessage(event, clientId),
      'bob 收到群消息',
    );
    const carolMessage = await wsCarol.waitFor(
      (event) => isNewMessage(event, clientId),
      'carol 收到群消息',
    );
    check(
      bobMessage.message.id === groupMessageId && carolMessage.message.id === groupMessageId,
      '群消息实时广播给所有成员',
    );

    const carolConversations = await api('GET', '/api/conversations', {
      token: carol.token,
    });
    const carolGroup = carolConversations.data?.conversations?.find(
      (item) => item.id === groupId,
    );
    check(carolGroup?.unreadCount === 1, '被拉入群的成员看到未读群消息');

    const wrongConversationRead = await api('POST', `/api/conversations/${dmId}/read`, {
      token: bob.token,
      body: { messageId: groupMessageId },
    });
    check(
      wrongConversationRead.status === 400 &&
        errorCode(wrongConversationRead) === 'INVALID_REQUEST',
      '不属于该会话的 messageId 标记已读 → 400',
    );
  }

  section('在线状态变化');
  {
    await wsCarol.close();
    await wsAlice.waitFor(
      (event) => isPresence(event, carol.user.id, false),
      'carol 离线广播',
    );
    check(true, '断开最后一个连接后广播离线');

    const wsCarolAgain = openSocket(carol.token);
    sockets.push(wsCarolAgain);
    await wsCarolAgain.opened;
    await wsAlice.waitFor(
      (event) => isPresence(event, carol.user.id, true),
      'carol 重新上线广播',
    );
    check(true, '重新连接后广播上线');
  }

  section('WS 鉴权关闭码');
  {
    const code = await unauthorizedCloseCode();
    check(code === 4001, '无效 token 的 WS 以 close code 4001 关闭', `实际 ${code}`);
  }

  section('群聊消息读取');
  {
    const groupHistory = await api(
      'GET',
      `/api/conversations/${groupId}/messages`,
      { token: carol.token },
    );
    check(
      groupHistory.status === 200 &&
        (groupHistory.data?.messages ?? []).some((message) => message.id === groupMessageId),
      '群成员可读取群历史消息',
    );
  }
}

try {
  await run();
} catch (error) {
  failures.push(error.message);
  console.error(`\n致命错误：${error.message}`);
} finally {
  for (const socket of sockets) {
    await socket.close();
  }
}

console.log(`\n${'-'.repeat(48)}`);
if (failures.length === 0) {
  console.log(`冒烟测试通过：${passed} 项检查全部成功。`);
  process.exit(0);
}
console.error(`冒烟测试失败：${passed} 项通过，${failures.length} 项失败。`);
for (const failure of failures) {
  console.error(`  - ${failure}`);
}
process.exit(1);
