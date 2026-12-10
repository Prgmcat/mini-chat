#!/usr/bin/env node
/**
 * mini-chat 对抗性 / 边界测试（QA 独立脚本）。
 *
 * 只依赖 Node.js >= 22 内置 fetch / WebSocket / crypto。
 * 目标：临时 QA 后端 http://127.0.0.1:18791（JWT_SECRET=qa-secret）。
 *
 * 通过不同的 127.0.0.x 源地址隔离服务端按 IP 的登录/注册限流，
 * 避免边界用例互相干扰。每个 section 用独立 WS 连接。
 *
 * 运行：
 *   QA_SECRET=qa-secret PORT=18791 node qa/scripts/adversarial.mjs
 */

import { createHmac, randomUUID } from 'node:crypto';

const PORT = Number(process.env.PORT ?? 18791);
const SECRET = process.env.QA_SECRET ?? 'qa-secret';
const PASSWORD = '123456';
const TIMEOUT = Number(process.env.QA_TIMEOUT ?? 6000);

// 本次运行的唯一后缀，允许在同一个数据库上重复执行本脚本。
const RUN = randomUUID().replace(/-/g, '').slice(0, 4);
const USER = {
  alpha: `qaalpha_${RUN}`,
  emoji: `qaemoji_${RUN}`,
  k: `qak_${RUN}`,
  d: `qad_${RUN}`,
  e: `qae_${RUN}`,
  f: `qaf_${RUN}`,
  pw6: `qapw6_${RUN}`,
  pw64: `qapw64_${RUN}`,
  tail: `qatail_${RUN}`,
  twenty: `q_${RUN}`.padEnd(20, 'x'),
};

let passed = 0;
const failures = [];
const observations = [];
const sectionResults = [];
let currentSection = '';

function section(name) {
  currentSection = name;
  console.log(`\n## ${name}`);
}

function check(cond, label, detail = '') {
  if (cond) {
    passed += 1;
    console.log(`  ✓ ${label}`);
  } else {
    failures.push(`[${currentSection}] ${label}${detail ? ` — ${detail}` : ''}`);
    console.error(`  ✗ ${label}${detail ? ` — ${detail}` : ''}`);
  }
}

function observe(label, value) {
  observations.push(`[${currentSection}] ${label}: ${typeof value === 'string' ? value : JSON.stringify(value)}`);
  console.log(`  · ${label}: ${typeof value === 'string' ? value : JSON.stringify(value)}`);
}

function base(ip) {
  return `http://${ip}:${PORT}`;
}

function wsBase(ip) {
  return `ws://${ip}:${PORT}/ws`;
}

async function api(ip, method, path, { token, body, rawBody, headers = {} } = {}) {
  const h = { ...headers };
  if (token) h.Authorization = `Bearer ${token}`;
  if (body !== undefined || rawBody !== undefined) h['Content-Type'] = 'application/json';
  const res = await fetch(base(ip) + path, {
    method,
    headers: h,
    body: rawBody !== undefined ? rawBody : body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      // 保留 null；text 里保留原文。
    }
  }
  return { status: res.status, data, text, headers: res.headers };
}

function errorCode(res) {
  return res?.data?.error?.code;
}

async function login(ip, username, password = PASSWORD) {
  const res = await api(ip, 'POST', '/api/auth/login', { body: { username, password } });
  if (res.status !== 200 || !res.data?.token) {
    throw new Error(`login ${username} via ${ip} failed: HTTP ${res.status} ${res.text}`);
  }
  return res.data;
}

async function register(ip, username, password = PASSWORD, nickname = username) {
  const res = await api(ip, 'POST', '/api/auth/register', {
    body: { username, password, nickname },
  });
  if (res.status !== 201 || !res.data?.token) {
    throw new Error(`register ${username} via ${ip} failed: HTTP ${res.status} ${res.text}`);
  }
  return res.data;
}

const b64url = (value) => Buffer.from(value).toString('base64url');

function signJwt(header, payload, secret = SECRET) {
  const h = b64url(JSON.stringify(header));
  const p = b64url(typeof payload === 'string' ? payload : JSON.stringify(payload));
  const sig = createHmac('sha256', secret).update(`${h}.${p}`).digest('base64url');
  return `${h}.${p}.${sig}`;
}

function jwt(sub, overrides = {}, secret = SECRET) {
  const now = Math.floor(Date.now() / 1000);
  const payload = {
    sub: String(sub),
    username: 'qa',
    iat: now,
    exp: now + 3600,
    ...overrides,
  };
  return signJwt({ alg: 'HS256', typ: 'JWT' }, payload, secret);
}

function openSocket(ip, token) {
  const url = `${wsBase(ip)}?token=${encodeURIComponent(token)}`;
  const socket = new WebSocket(url);
  const queue = [];
  const waiters = new Set();
  const closedPromise = new Promise((resolve) => {
    socket.addEventListener('close', (event) => resolve({ code: event.code, reason: event.reason }), {
      once: true,
    });
  });

  socket.addEventListener('error', () => {
    // 由 opened / waitFor 超时暴露。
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
        clearTimeout(waiter.timer);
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
        reject(new Error('WebSocket 连接失败'));
      },
      { once: true },
    );
  });

  function waitFor(predicate, label = 'WS 事件', timeout = TIMEOUT) {
    const index = queue.findIndex(predicate);
    if (index >= 0) return Promise.resolve(queue.splice(index, 1)[0]);
    return new Promise((resolve, reject) => {
      const waiter = { predicate, resolve };
      waiter.timer = setTimeout(() => {
        waiters.delete(waiter);
        reject(new Error(`等待超时：${label}`));
      }, timeout);
      waiters.add(waiter);
    });
  }

  async function expectNoEvent(predicate, label, duration = 1200) {
    const index = queue.findIndex(predicate);
    if (index >= 0) {
      const event = queue.splice(index, 1)[0];
      throw new Error(`${label}：不应出现的事件 ${JSON.stringify(event)}`);
    }
    return new Promise((resolve, reject) => {
      const waiter = {
        predicate,
        resolve: (event) => {
          clearTimeout(timer);
          waiters.delete(waiter);
          reject(new Error(`${label}：不应出现的事件 ${JSON.stringify(event)}`));
        },
      };
      waiters.add(waiter);
      const timer = setTimeout(() => {
        waiters.delete(waiter);
        resolve();
      }, duration);
    });
  }

  function send(payload) {
    socket.send(JSON.stringify(payload));
  }

  async function close() {
    try {
      if (socket.readyState === WebSocket.CONNECTING || socket.readyState === WebSocket.OPEN) {
        socket.close(1000, 'qa done');
      }
      await Promise.race([closedPromise, new Promise((resolve) => setTimeout(resolve, 1000))]);
    } catch {
      // ignore
    }
  }

  return { socket, opened, waitFor, expectNoEvent, send, close, closedPromise };
}

function isPresence(event, userId, online) {
  return event.type === 'presence.changed' && event.userId === userId && event.online === online;
}

function isNewMessage(event, clientId) {
  return event.type === 'message.new' && event.clientId === clientId;
}

function isWsError(event, code) {
  return event.type === 'error' && (!code || event.code === code);
}

function ascending(messages) {
  return messages.every((m, i) => i === 0 || messages[i - 1].id < m.id);
}

function isoUtcMillis(value) {
  return /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/.test(value ?? '');
}

async function sendAndAck(ws, conversationId, content, extra = {}) {
  const clientId = `qa-${randomUUID()}`;
  ws.send({ type: 'message.send', clientId, conversationId, content, ...extra });
  const event = await ws.waitFor((e) => isNewMessage(e, clientId), `ack ${clientId}`);
  return event.message;
}

const sockets = [];

async function run() {
  // ============================================================ JWT / 鉴权
  section('JWT 与 HTTP 鉴权');
  {
    const IP = '127.0.0.2';
    const alice = await login(IP, 'alice');
    const bob = await login(IP, 'bob');
    const ok = await api(IP, 'GET', '/api/me', { token: alice.token });
    check(ok.status === 200 && ok.data?.user?.id === alice.user.id, '有效 token 可访问 /api/me');

    const protectedCalls = [
      ['GET', '/api/me'],
      ['GET', '/api/users'],
      ['GET', '/api/conversations'],
      ['POST', '/api/conversations/dm'],
      ['POST', '/api/conversations/group'],
      ['GET', '/api/conversations/1'],
      ['GET', '/api/conversations/1/messages'],
      ['POST', '/api/conversations/1/read'],
    ];
    for (const [method, path] of protectedCalls) {
      const res = await api(IP, method, path, {
        body: method === 'POST' ? {} : undefined,
      });
      check(
        res.status === 401 && errorCode(res) === 'UNAUTHORIZED',
        `${method} ${path} 无 token → 401 UNAUTHORIZED`,
        `status=${res.status} code=${errorCode(res)}`,
      );
    }

    const malformed = [
      ['空 Bearer', 'Bearer'],
      ['仅空格 Bearer', 'Bearer    '],
      ['错误前缀', 'Token abc'],
      ['无空格 Bearer', 'Bearerabc'],
    ];
    for (const [label, header] of malformed) {
      const res = await api(IP, 'GET', '/api/me', { headers: { Authorization: header } });
      check(res.status === 401 && errorCode(res) === 'UNAUTHORIZED', `Authorization ${label} → 401`);
    }

    const badTokens = [
      ['垃圾串', 'not-a-jwt'],
      ['错误密钥签名', jwt(alice.user.id, {}, 'wrong-secret')],
      ['alg=none', `${b64url(JSON.stringify({ alg: 'none', typ: 'JWT' }))}.${b64url(
        JSON.stringify({ sub: String(alice.user.id), exp: Math.floor(Date.now() / 1000) + 3600 }),
      )}.`],
      ['HS512', signJwt({ alg: 'HS512', typ: 'JWT' }, { sub: String(alice.user.id), exp: Math.floor(Date.now() / 1000) + 3600 })],
      ['已过期', jwt(alice.user.id, { exp: Math.floor(Date.now() / 1000) - 60 })],
      ['缺少 exp', jwt(alice.user.id, { exp: undefined })],
      ['sub=0', jwt(0)],
      ['sub=abc', jwt('abc')],
      ['不存在的用户 id', jwt(999999)],
    ];
    for (const [label, token] of badTokens) {
      const res = await api(IP, 'GET', '/api/me', { token });
      check(res.status === 401 && errorCode(res) === 'UNAUTHORIZED', `JWT ${label} → 401 UNAUTHORIZED`, `status=${res.status}`);
    }

    for (const [label, token] of badTokens) {
      const ws = openSocket(IP, token);
      sockets.push(ws);
      let closeInfo;
      try {
        closeInfo = await Promise.race([
          ws.closedPromise,
          new Promise((resolve) => setTimeout(() => resolve(null), TIMEOUT)),
        ]);
        check(closeInfo?.code === 4001, `WS ${label} → close 4001`, JSON.stringify(closeInfo));
      } catch (error) {
        check(false, `WS ${label} → close 4001`, error.message);
      } finally {
        await ws.close();
      }
    }

    const missing = new WebSocket(wsBase(IP));
    sockets.push({
      close: async () => {
        try {
          missing.close();
        } catch {
          // ignore
        }
      },
    });
    const missingClose = await Promise.race([
      new Promise((resolve) => missing.addEventListener('close', (e) => resolve({ code: e.code, reason: e.reason }), { once: true })),
      new Promise((resolve) => setTimeout(() => resolve(null), TIMEOUT)),
    ]);
    check(missingClose?.code === 4001, 'WS 无 token → close 4001', JSON.stringify(missingClose));
    check(missingClose?.reason === 'unauthorized' || missingClose?.reason === '', `WS 4001 reason=unauthorized`, missingClose?.reason);

    // 在线快照 / 自己在线
    const ws = openSocket(IP, bob.token);
    sockets.push(ws);
    await ws.opened;
    const snap = await ws.waitFor((e) => e.type === 'presence.snapshot', 'bob snapshot');
    check(Array.isArray(snap.userIds) && snap.userIds.includes(bob.user.id), 'presence.snapshot 包含自己');
    check(
      snap.userIds.every((v, i) => i === 0 || snap.userIds[i - 1] < v),
      'presence.snapshot userIds 升序',
      JSON.stringify(snap.userIds),
    );
    await ws.close();
  }

  // ============================================================ 注册校验
  section('注册参数校验');
  let alpha; // qaalpha
  {
    const IP = '127.0.0.2';
    const reg = (body) => api(IP, 'POST', '/api/auth/register', { body });

    const trimmed = await reg({ username: `  ${USER.alpha}  `, password: '123456', nickname: '  Alpha  ' });
    alpha = trimmed.data;
    check(trimmed.status === 201, '用户名/昵称首尾空格被 trim 后注册成功', `status=${trimmed.status}`);
    check(trimmed.data?.user?.username === USER.alpha && trimmed.data?.user?.nickname === 'Alpha', '存储值为 trim 后的值');
    check(trimmed.data?.user?.online === false, '注册响应 online=false');
    check(!JSON.stringify(trimmed.data).includes('password_hash'), '注册响应不含 password_hash');

    let res = await reg({ username: USER.alpha, password: '123456', nickname: 'Alpha2' });
    check(res.status === 409 && errorCode(res) === 'USERNAME_TAKEN', '重复用户名（完全一致）→ 409 USERNAME_TAKEN');
    res = await reg({ username: USER.alpha.toUpperCase(), password: '123456', nickname: 'Alpha3' });
    check(res.status === 409 && errorCode(res) === 'USERNAME_TAKEN', '重复用户名（大小写不同）→ 409 USERNAME_TAKEN');

    const boundaries = [
      ['用户名 2 位', { username: 'ab', password: '123456', nickname: 'N' }],
      ['用户名 21 位', { username: 'a'.repeat(21), password: '123456', nickname: 'N' }],
      ['用户名含连字符', { username: 'ab-cd', password: '123456', nickname: 'N' }],
      ['用户名含空格', { username: 'ab cd', password: '123456', nickname: 'N' }],
      ['密码 5 位', { username: 'qapw5', password: '12345', nickname: 'N' }],
      ['密码 65 位', { username: 'qapw65', password: 'a'.repeat(65), nickname: 'N' }],
      ['昵称空白', { username: 'qanick', password: '123456', nickname: '   ' }],
      ['昵称 21 字符', { username: 'qanick21', password: '123456', nickname: '你'.repeat(21) }],
    ];
    for (const [label, body] of boundaries) {
      const r = await reg(body);
      check(r.status === 400 && errorCode(r) === 'INVALID_REQUEST', `${label} → 400 INVALID_REQUEST`, `status=${r.status}`);
    }

    res = await api(IP, 'POST', '/api/auth/register', { rawBody: '{"username":' });
    check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', '畸形 JSON → 400 INVALID_REQUEST');
    res = await api(IP, 'POST', '/api/auth/register', { rawBody: '' });
    check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', '空 body → 400 INVALID_REQUEST');

    const huge = JSON.stringify({ username: 'qahuge', password: '123456', nickname: 'x'.repeat(70 * 1024) });
    res = await api(IP, 'POST', '/api/auth/register', { rawBody: huge });
    check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', '>64KB body → 400 INVALID_REQUEST', `status=${res.status}`);

    // 协议未规定 trailing data；实现只解码第一个 JSON 值，记录为观察项。
    res = await api(IP, 'POST', '/api/auth/register', {
      rawBody: JSON.stringify({ username: USER.tail, password: '123456', nickname: 'Tail' }) + '{"extra":1}',
    });
    observe('注册请求 JSON 后附加内容', `status=${res.status} code=${errorCode(res)}`);
  }

  section('注册/登录边界值（合法）');
  {
    // 独立源 IP，避免与上一节的注册限流桶共用 20 次额度。
    const IP = '127.0.0.4';
    const reg = (body) => api(IP, 'POST', '/api/auth/register', { body });

    let r = await reg({ username: USER.k, password: '123456', nickname: 'K' });
    check(r.status === 201, '用户名 3 位 / 昵称 1 字符 → 201', `status=${r.status}`);
    r = await reg({ username: USER.twenty, password: '123456', nickname: '你'.repeat(20) });
    check(r.status === 201 && r.data?.user?.username.length === 20, '用户名 20 位 / 昵称 20 字符 → 201', `status=${r.status}`);
    r = await reg({ username: USER.pw6, password: 'a'.repeat(6), nickname: 'P6' });
    check(r.status === 201, '密码 6 位 → 201', `status=${r.status}`);
    r = await reg({ username: USER.pw64, password: 'a'.repeat(64), nickname: 'P64' });
    check(r.status === 201, '密码 64 位 → 201', `status=${r.status}`);

    const emojiPassword = '😀'.repeat(64); // 64 runes / 256 bytes
    r = await reg({ username: USER.emoji, password: emojiPassword, nickname: 'Emoji' });
    check(r.status === 201, '64 个 Unicode emoji 密码（>64 字节）→ 201', `status=${r.status}`);
    const emojiLogin = await api(IP, 'POST', '/api/auth/login', { body: { username: USER.emoji, password: emojiPassword } });
    check(emojiLogin.status === 200, '同一 Unicode 密码可登录', `status=${emojiLogin.status}`);

    const cases = [
      ['大小写不敏感登录', 'ALICE', '123456', 200, null],
      ['用户名首尾空格', '  alice ', '123456', 200, null],
      ['错误密码', 'alice', 'wrong', 401, 'INVALID_CREDENTIALS'],
      ['不存在用户', 'no_such_user_x', '123456', 401, 'INVALID_CREDENTIALS'],
      ['空用户名', '', '123456', 400, 'INVALID_REQUEST'],
      ['空密码', 'alice', '', 400, 'INVALID_REQUEST'],
    ];
    for (const [label, username, password, status, code] of cases) {
      const res = await api(IP, 'POST', '/api/auth/login', { body: { username, password } });
      const codeOk = code == null || errorCode(res) === code;
      check(res.status === status && codeOk, `登录 ${label} → ${status}${code ? ` ${code}` : ''}`, `status=${res.status} code=${errorCode(res)}`);
    }
  }

  // 工作账号：使用注册边界 section 里的账号（127.0.0.2 的注册桶已接近上限，改用另一 IP 登录）
  const IP = '127.0.0.3';
  const A = await login(IP, USER.alpha);
  const B = await login(IP, USER.emoji, '😀'.repeat(64));
  const C = await login(IP, USER.k);
  const ALICE = await login(IP, 'alice');
  const BOB = await login(IP, 'bob');
  check(
    A.user.username === USER.alpha && B.user.username === USER.emoji && C.user.username === USER.k,
    '三个 QA 工作账号可登录',
  );

  // ============================================================ 会话 IDOR
  section('会话 / 消息 IDOR 与私聊边界');
  let dmAB;
  {
    let res = await api(IP, 'POST', '/api/conversations/dm', { token: A.token, body: { userId: B.user.id } });
    dmAB = res.data?.conversation;
    check((res.status === 201 || res.status === 200) && dmAB?.type === 'dm', 'A→B 创建/复用 DM → 200/201', `status=${res.status}`);
    check(dmAB?.name === null && dmAB?.members?.length === 2, 'DM name=null 且成员数 2');
    check(dmAB?.members.some((m) => m.id === A.user.id) && dmAB?.members.some((m) => m.id === B.user.id), 'DM 成员包含双方');
    check(dmAB?.lastMessage === null && dmAB?.unreadCount === 0, '空 DM lastMessage=null、unreadCount=0');

    const idorCases = [
      ['非成员读取会话', 'GET', `/api/conversations/${dmAB.id}`],
      ['非成员读取历史', 'GET', `/api/conversations/${dmAB.id}/messages`],
      ['非成员标记已读', 'POST', `/api/conversations/${dmAB.id}/read`],
    ];
    for (const [label, method, path] of idorCases) {
      res = await api(IP, method, path, { token: C.token, body: method === 'POST' ? { messageId: 1 } : undefined });
      check(res.status === 404 && errorCode(res) === 'NOT_FOUND', `${label} → 404 NOT_FOUND`, `status=${res.status} code=${errorCode(res)}`);
    }

    // C 通过 WS 向 A/B 的 DM 发消息
    const wsC = openSocket(IP, C.token);
    sockets.push(wsC);
    await wsC.opened;
    await wsC.waitFor((e) => e.type === 'presence.snapshot');
    const cid = `qa-idor-${randomUUID()}`;
    wsC.send({ type: 'message.send', clientId: cid, conversationId: dmAB.id, content: 'idor attempt' });
    const err = await wsC.waitFor((e) => isWsError(e), '非成员 WS 发消息错误');
    check(err.code === 'NOT_FOUND' && err.clientId === cid, '非成员 WS 发消息 → error NOT_FOUND 且回传 clientId', JSON.stringify(err));
    const hist = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages`, { token: A.token });
    check(!(hist.data?.messages ?? []).some((m) => m.content === 'idor attempt'), '未授权消息未落库');
    await wsC.close();

    // 私聊参数边界
    const dmCases = [
      ['userId 不存在', 999999],
      ['userId 等于自己', A.user.id],
      ['userId=0', 0],
      ['userId 负数', -5],
      ['userId 浮点', 2.5],
      ['userId 字符串', '2'],
    ];
    for (const [label, userId] of dmCases) {
      res = await api(IP, 'POST', '/api/conversations/dm', { token: A.token, body: { userId } });
      check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', `DM ${label} → 400 INVALID_REQUEST`, `status=${res.status}`);
    }

    // 并发幂等：D/E 使用前面已注册的账号，避免继续消耗注册限流额度。
    const D = await login(IP, USER.pw64, 'a'.repeat(64));
    const E = await login(IP, USER.tail);
    const requests = [];
    for (let i = 0; i < 5; i += 1) {
      requests.push(api(IP, 'POST', '/api/conversations/dm', { token: D.token, body: { userId: E.user.id } }));
      requests.push(api(IP, 'POST', '/api/conversations/dm', { token: E.token, body: { userId: D.user.id } }));
    }
    const results = await Promise.all(requests);
    const statuses = results.map((r) => r.status);
    const ids = new Set(results.map((r) => r.data?.conversation?.id));
    const createdCount = statuses.filter((s) => s === 201).length;
    check(statuses.every((s) => s === 200 || s === 201), '并发创建 DM 全部返回 200/201', statuses.join(','));
    check(ids.size === 1 && !ids.has(undefined), '并发创建 DM 复用同一会话', [...ids].join(','));
    check(createdCount === 1, '并发创建 DM 仅一次 201', `201 count=${createdCount}`);
  }

  // ============================================================ 群聊
  section('群聊创建边界');
  let groupABC;
  {
    const create = (body) => api(IP, 'POST', '/api/conversations/group', { token: A.token, body });
    let res = await create({ name: '  QA 群  ', memberIds: [B.user.id, C.user.id] });
    groupABC = res.data?.conversation;
    check(res.status === 201 && groupABC?.type === 'group', '合法建群 → 201');
    check(groupABC?.name === 'QA 群', '群名首尾空格被 trim');
    check(groupABC?.members?.length === 3 && groupABC?.members?.[0]?.id === A.user.id, '创建者自动入群且排序第一');

    const cases = [
      ['重复成员 id', { name: 'dup', memberIds: [B.user.id, B.user.id] }],
      ['不存在成员 id', { name: 'missing', memberIds: [999999] }],
      ['成员为空数组', { name: 'empty', memberIds: [] }],
      ['只有创建者自己', { name: 'self', memberIds: [A.user.id] }],
      ['成员 id 为 0', { name: 'zero', memberIds: [0] }],
      ['成员 id 负数', { name: 'neg', memberIds: [-1] }],
      ['群名空白', { name: '   ', memberIds: [B.user.id] }],
      ['群名 31 字符', { name: '你'.repeat(31), memberIds: [B.user.id] }],
      ['重复创建者+重复成员', { name: 'dupself', memberIds: [A.user.id, A.user.id, B.user.id] }],
    ];
    for (const [label, body] of cases) {
      res = await create(body);
      check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', `建群 ${label} → 400 INVALID_REQUEST`, `status=${res.status} code=${errorCode(res)}`);
    }

    res = await create({ name: '自己加别人', memberIds: [A.user.id, B.user.id] });
    check(res.status === 201 && res.data?.conversation?.members?.length === 2, 'memberIds 含自己时忽略本人 → 201 且成员 2 人', `status=${res.status}`);
    res = await create({ name: '你'.repeat(30), memberIds: [B.user.id] });
    check(res.status === 201, '群名 30 字符 → 201', `status=${res.status}`);
    res = await create({ name: '群', memberIds: [B.user.id, C.user.id] });
    check(res.status === 201, '群名 1 字符 → 201');
  }

  section('会话读取与排序');
  {
    let res = await api(IP, 'GET', `/api/conversations/${dmAB.id}`, { token: C.token });
    check(res.status === 404, '非成员读取单个会话 → 404');
    res = await api(IP, 'GET', '/api/conversations/999999', { token: A.token });
    check(res.status === 404 && errorCode(res) === 'NOT_FOUND', '不存在的会话 → 404 NOT_FOUND');
    res = await api(IP, 'GET', '/api/conversations/abc', { token: A.token });
    check(res.status === 404, '非数字会话 id → 404', `status=${res.status}`);
    res = await api(IP, 'GET', '/api/conversations/0', { token: A.token });
    check(res.status === 404, '会话 id=0 → 404', `status=${res.status}`);

    const list = await api(IP, 'GET', '/api/conversations', { token: A.token });
    const ids = (list.data?.conversations ?? []).map((c) => c.id);
    check(!ids.includes(999999), '列表不包含不存在会话');
    check(list.data?.conversations?.every((c) => c.members.some((m) => m.id === A.user.id)), '列表仅包含自己是成员的会话');
    const times = (list.data?.conversations ?? []).map((c) => c.updatedAt);
    check(times.every((v, i) => i === 0 || times[i - 1] >= v), '会话列表按 updatedAt 降序', times.join(','));
  }

  // ============================================================ 消息 / 分页 / 未读
  section('消息发送、历史分页与未读');
  {
    // 新 DM：A-B（复用 dmAB）。先清空未读：B 标记最新消息。
    const wsA = openSocket(IP, A.token);
    const wsB = openSocket(IP, B.token);
    sockets.push(wsA, wsB);
    await wsA.opened;
    await wsB.opened;
    await wsA.waitFor((e) => e.type === 'presence.snapshot');
    await wsB.waitFor((e) => e.type === 'presence.snapshot');

    // 先在群聊里留一条消息，供后面的“跨会话 messageId 已读”用例使用。
    const groupMsg = await sendAndAck(wsA, groupABC.id, 'hello group');

    // 3 条消息，分页边界
    const m1 = await sendAndAck(wsA, dmAB.id, 'm1');
    const m2 = await sendAndAck(wsA, dmAB.id, 'm2');
    const m3 = await sendAndAck(wsB, dmAB.id, 'm3');

    let res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?limit=2`, { token: A.token });
    let msgs = res.data?.messages ?? [];
    check(res.status === 200 && msgs.length === 2 && res.data?.hasMore === true, 'limit=2 / 共 3 条 → 2 条且 hasMore=true');
    check(ascending(msgs) && msgs.at(-1).id === m3.id, '最新一页按 id 升序且最后一条最新');
    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?limit=3`, { token: A.token });
    check((res.data?.messages ?? []).length === 3 && res.data?.hasMore === false, 'limit=3 / 共 3 条 → 3 条且 hasMore=false');
    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?limit=100`, { token: A.token });
    check(res.status === 200 && res.data?.hasMore === false, 'limit=100 → 200');

    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?limit=2&beforeId=${msgs[0].id}`, { token: A.token });
    check(res.status === 200, 'beforeId 分页 → 200');
    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?beforeId=${m1.id}`, { token: A.token });
    check((res.data?.messages ?? []).length === 0 && res.data?.hasMore === false, 'beforeId=最早消息 id → 空且 hasMore=false');
    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?beforeId=999999`, { token: A.token });
    check((res.data?.messages ?? []).length === 3, 'beforeId 大于最大 id → 返回最新一页');
    res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?limit=1`, { token: A.token });
    check((res.data?.messages ?? []).length === 1 && res.data?.hasMore === true, 'limit=1 → 1 条且 hasMore=true');

    const badQueries = [
      ['limit=0', 'limit=0'],
      ['limit=101', 'limit=101'],
      ['limit=-1', 'limit=-1'],
      ['limit=abc', 'limit=abc'],
      ['limit=1.5', 'limit=1.5'],
      ['beforeId=0', 'beforeId=0'],
      ['beforeId=-1', 'beforeId=-1'],
      ['beforeId=abc', 'beforeId=abc'],
    ];
    for (const [label, qs] of badQueries) {
      res = await api(IP, 'GET', `/api/conversations/${dmAB.id}/messages?${qs}`, { token: A.token });
      check(res.status === 400 && errorCode(res) === 'INVALID_REQUEST', `${label} → 400 INVALID_REQUEST`, `status=${res.status}`);
    }

    // 未读语义：B 视角有 m1,m2,m3 三条未读（A 发 2、B 发 1 不应计）
    // 先由 B 标记 m1，再看剩余；然后回退读取不应增加。
    res = await api(IP, 'GET', '/api/conversations', { token: B.token });
    let bConv = res.data?.conversations?.find((c) => c.id === dmAB.id);
    check(bConv?.unreadCount === 2, 'B 未读数仅统计对方发送的 2 条', `actual=${bConv?.unreadCount}`);
    res = await api(IP, 'GET', '/api/conversations', { token: A.token });
    let aConv = res.data?.conversations?.find((c) => c.id === dmAB.id);
    check(aConv?.unreadCount === 1, 'A 未读仅统计 B 发送的 1 条', `actual=${aConv?.unreadCount}`);

    let read = await api(IP, 'POST', `/api/conversations/${dmAB.id}/read`, { token: B.token, body: { messageId: m2.id } });
    check(read.status === 204, 'B 标记已读到 m2 → 204');
    res = await api(IP, 'GET', '/api/conversations', { token: B.token });
    bConv = res.data?.conversations?.find((c) => c.id === dmAB.id);
    check(bConv?.unreadCount === 0, '已读到 m2 后未读清零', `actual=${bConv?.unreadCount}`);

    read = await api(IP, 'POST', `/api/conversations/${dmAB.id}/read`, { token: B.token, body: { messageId: m1.id } });
    check(read.status === 204, '回退读取更早消息 → 204');
    res = await api(IP, 'GET', '/api/conversations', { token: B.token });
    bConv = res.data?.conversations?.find((c) => c.id === dmAB.id);
    check(bConv?.unreadCount === 0, 'last_read 不回退（仍未读 0）', `actual=${bConv?.unreadCount}`);

    const badReads = [
      ['不存在 messageId', 999999],
      ['messageId=0', 0],
      ['messageId 负数', -1],
    ];
    for (const [label, messageId] of badReads) {
      read = await api(IP, 'POST', `/api/conversations/${dmAB.id}/read`, { token: B.token, body: { messageId } });
      check(read.status === 400 && errorCode(read) === 'INVALID_REQUEST', `已读 ${label} → 400 INVALID_REQUEST`, `status=${read.status}`);
    }
    // 属于其他会话的消息
    read = await api(IP, 'POST', `/api/conversations/${dmAB.id}/read`, {
      token: B.token,
      body: { messageId: groupMsg.id },
    });
    check(read.status === 400 && errorCode(read) === 'INVALID_REQUEST', '已读跨会话 messageId → 400 INVALID_REQUEST', `status=${read.status}`);

    // 内容 trim
    const trimmed = await sendAndAck(wsA, dmAB.id, '  trim me  ');
    check(trimmed.content === 'trim me', '消息内容首尾空格被 trim 后存储/广播', JSON.stringify(trimmed.content));

    // 未读跨会话独立：C 的群未读
    const cList = await api(IP, 'GET', '/api/conversations', { token: C.token });
    const cGroup = cList.data?.conversations?.find((c) => c.id === groupABC.id);
    check(cGroup?.unreadCount === 1 && cGroup?.lastMessage?.id === groupMsg.id, '群成员 C 未读 1 且 lastMessage 正确', JSON.stringify(cGroup));
    const aList = await api(IP, 'GET', '/api/conversations', { token: A.token });
    const aGroup = aList.data?.conversations?.find((c) => c.id === groupABC.id);
    check(aGroup?.unreadCount === 0, '群发送者自己不增加未读');
    check(aGroup?.lastMessage?.id === groupMsg.id && aGroup?.updatedAt === groupMsg.createdAt, '群会话 updatedAt = 最后消息 createdAt');
    check(isoUtcMillis(groupMsg.createdAt), '消息 createdAt 为 ISO 8601 UTC 毫秒格式', groupMsg.createdAt);

    await wsA.close();
    await wsB.close();
  }

  // ============================================================ WS 事件边界
  section('WebSocket 事件校验');
  {
    const wsA = openSocket(IP, A.token);
    const wsB = openSocket(IP, B.token);
    sockets.push(wsA, wsB);
    await wsA.opened;
    await wsB.opened;
    await wsA.waitFor((e) => e.type === 'presence.snapshot');
    await wsB.waitFor((e) => e.type === 'presence.snapshot');

    wsA.send({ type: 'ping' });
    const pong = await wsA.waitFor((e) => e.type === 'pong', 'pong');
    check(pong.type === 'pong', 'ping → pong');

    wsA.send({ type: 'nope' });
    let err = await wsA.waitFor((e) => isWsError(e), 'unknown event');
    check(err.code === 'INVALID_REQUEST' && /unknown/i.test(err.message ?? ''), '未知 type → INVALID_REQUEST unknown event', JSON.stringify(err));

    wsA.socket.send('not-json');
    err = await wsA.waitFor((e) => isWsError(e), 'invalid payload');
    check(err.code === 'INVALID_REQUEST' && /invalid payload/i.test(err.message ?? ''), '非法 JSON 帧 → INVALID_REQUEST invalid payload', JSON.stringify(err));

    wsA.send({});
    err = await wsA.waitFor((e) => isWsError(e), 'empty event');
    check(err.code === 'INVALID_REQUEST', '缺少 type → INVALID_REQUEST', JSON.stringify(err));

    // clientId 校验
    const baseMsg = { type: 'message.send', conversationId: dmAB.id, content: 'x' };
    for (const [label, payload, expectClientIdEcho] of [
      ['缺少 clientId', { ...baseMsg }, false],
      ['clientId 空串', { ...baseMsg, clientId: '' }, false],
      ['clientId 65 字符', { ...baseMsg, clientId: 'c'.repeat(65) }, false],
    ]) {
      wsA.send(payload);
      err = await wsA.waitFor((e) => isWsError(e, 'INVALID_REQUEST'), label);
      check(true, `${label} → INVALID_REQUEST`, JSON.stringify(err));
      if (expectClientIdEcho) check(err.clientId === payload.clientId, `${label} 回传 clientId`);
    }

    // clientId 64 字符合法
    const okCid = 'c'.repeat(64);
    wsA.send({ ...baseMsg, clientId: okCid, content: 'clientid-64' });
    const ack64 = await wsA.waitFor((e) => isNewMessage(e, okCid), 'clientId 64 ack');
    check(ack64.message.content === 'clientid-64', 'clientId 64 字符 → 消息成功');

    // 内容边界
    const long2000 = '你'.repeat(2000);
    const cid2000 = `qa-${randomUUID()}`;
    wsA.send({ type: 'message.send', clientId: cid2000, conversationId: dmAB.id, content: long2000 });
    const ack2000 = await wsA.waitFor((e) => isNewMessage(e, cid2000), '2000 chars ack');
    check(ack2000.message.content.length === 2000, '2000 字符内容 → 成功');

    const cid2001 = `qa-${randomUUID()}`;
    wsA.send({ type: 'message.send', clientId: cid2001, conversationId: dmAB.id, content: '你'.repeat(2001) });
    err = await wsA.waitFor((e) => isWsError(e, 'INVALID_REQUEST'), '2001 chars');
    check(err.clientId === cid2001 && /2000/.test(err.message ?? ''), '2001 字符 → INVALID_REQUEST 且回传 clientId', JSON.stringify(err));

    wsA.send({ type: 'message.send', clientId: `qa-${randomUUID()}`, conversationId: dmAB.id, content: '   ' });
    err = await wsA.waitFor((e) => isWsError(e, 'INVALID_REQUEST'), 'blank content');
    check(/content/.test(err.message ?? ''), '空白 content → INVALID_REQUEST content is required', JSON.stringify(err));

    for (const [label, conversationId] of [
      ['conversationId=0', 0],
      ['conversationId 负数', -1],
      ['不存在的会话', 999999],
    ]) {
      const cid = `qa-${randomUUID()}`;
      wsA.send({ type: 'message.send', clientId: cid, conversationId, content: 'x' });
      err = await wsA.waitFor((e) => isWsError(e), label);
      check(err.clientId === cid, `${label} → error 且回传 clientId`, JSON.stringify(err));
      if (conversationId === 999999) check(err.code === 'NOT_FOUND', '不存在会话 → NOT_FOUND', err.code);
      else check(err.code === 'INVALID_REQUEST', `${label} → INVALID_REQUEST`, err.code);
    }

    // 同一用户多连接均收到自己消息
    const wsA2 = openSocket(IP, A.token);
    sockets.push(wsA2);
    await wsA2.opened;
    await wsA2.waitFor((e) => e.type === 'presence.snapshot');
    const cidMulti = `qa-${randomUUID()}`;
    wsA2.send({ type: 'message.send', clientId: cidMulti, conversationId: dmAB.id, content: 'multi-conn' });
    const [ack1, ack2, ackB] = await Promise.all([
      wsA.waitFor((e) => isNewMessage(e, cidMulti), 'conn1 ack'),
      wsA2.waitFor((e) => isNewMessage(e, cidMulti), 'conn2 ack'),
      wsB.waitFor((e) => isNewMessage(e, cidMulti), 'B recv'),
    ]);
    check(ack1.message.id === ack2.message.id && ack2.message.id === ackB.message.id, '同一用户多连接 + 对方都收到同一消息');

    // 二进制帧（实现忽略帧类型）：记录行为
    try {
      wsA.socket.send(Buffer.from(JSON.stringify({ type: 'ping' })));
      const binPong = await wsA.waitFor((e) => e.type === 'pong', 'binary ping pong', 1500);
      observe('二进制 JSON 帧', `服务端接受并回复 ${binPong.type}`);
    } catch (error) {
      observe('二进制 JSON 帧', `未被接受：${error.message}`);
    }

    await wsA.close();
    await wsA2.close();
    await wsB.close();
  }

  // ============================================================ Presence 多连接
  section('Presence 多连接');
  {
    const observer = openSocket(IP, ALICE.token);
    sockets.push(observer);
    await observer.opened;
    await observer.waitFor((e) => e.type === 'presence.snapshot');

    const F = await login(IP, USER.pw6, 'a'.repeat(6));
    const f1 = openSocket(IP, F.token);
    sockets.push(f1);
    await f1.opened;
    await f1.waitFor((e) => e.type === 'presence.snapshot');
    await observer.waitFor((e) => isPresence(e, F.user.id, true), 'F 上线');
    check(true, '第一个连接 → presence.changed online');

    const f2 = openSocket(IP, F.token);
    sockets.push(f2);
    await f2.opened;
    const snap2 = await f2.waitFor((e) => e.type === 'presence.snapshot');
    check(snap2.userIds.includes(F.user.id), '第二个连接快照包含自己');
    await observer.expectNoEvent((e) => isPresence(e, F.user.id, true), '第二个连接不应重复上线广播');
    check(true, '第二个连接不重复广播 online');

    let users = await api(IP, 'GET', '/api/users', { token: ALICE.token });
    let fView = users.data?.users?.find((u) => u.id === F.user.id);
    check(fView?.online === true, '两个连接时 REST online=true');

    await f1.close();
    await observer.expectNoEvent((e) => isPresence(e, F.user.id, false), '关闭一个连接不应离线');
    check(true, '关闭一个连接不广播 offline');
    users = await api(IP, 'GET', '/api/users', { token: ALICE.token });
    fView = users.data?.users?.find((u) => u.id === F.user.id);
    check(fView?.online === true, '仍有一个连接时 REST online=true');

    await f2.close();
    await observer.waitFor((e) => isPresence(e, F.user.id, false), 'F 离线');
    check(true, '关闭最后一个连接 → presence.changed offline');
    users = await api(IP, 'GET', '/api/users', { token: ALICE.token });
    fView = users.data?.users?.find((u) => u.id === F.user.id);
    check(fView?.online === false, '全部断开后 REST online=false');

    await observer.close();
  }

  // ============================================================ 契约细节
  section('契约细节');
  {
    let res = await api(IP, 'GET', '/api/users', { token: A.token });
    check(res.headers.get('content-type')?.includes('application/json'), '响应 Content-Type 为 application/json');
    const users = res.data?.users ?? [];
    check(!users.some((u) => u.id === A.user.id), '/api/users 排除自己');
    check(users.every((u, i) => i === 0 || users[i - 1].id < u.id), '/api/users 按 id 升序');
    check(users.every((u) => Number.isInteger(u.id) && u.id > 0), '用户 id 为正整数');
    check(users.every((u) => !('password_hash' in u)), '/api/users 不含 password_hash');
    check(users.every((u) => /^#[0-9A-Fa-f]{6}$/.test(u.avatarColor ?? '')), 'avatarColor 为十六进制颜色');

    const cors = await fetch(`${base(IP)}/api/me`, { method: 'OPTIONS' });
    check(cors.status === 204 && cors.headers.get('access-control-allow-origin') === '*', 'OPTIONS 预检 → 204 且 CORS *', `status=${cors.status}`);

    res = await api(IP, 'GET', '/api/nope', { token: A.token });
    check(res.status === 404 && errorCode(res) === 'NOT_FOUND', '未知路由 → 404 NOT_FOUND');
    const wrongMethod = await api(IP, 'GET', '/api/auth/login');
    observe('GET /api/auth/login', `status=${wrongMethod.status} allow=${wrongMethod.headers.get('allow')}`);
    check(wrongMethod.status === 405 || wrongMethod.status === 404, '错误 method 返回 405/404（协议未规定）');

    const errShape = await api(IP, 'GET', '/api/me');
    check(
      typeof errShape.data?.error?.code === 'string' && typeof errShape.data?.error?.message === 'string',
      '错误响应为 {error:{code,message}}',
    );

    res = await api(IP, 'GET', `/api/conversations/${groupABC.id}`, { token: A.token });
    const conv = res.data?.conversation;
    check(Number.isInteger(conv?.id) && conv.id > 0, '会话 id 为正整数');
    check(isoUtcMillis(conv?.createdAt) && isoUtcMillis(conv?.updatedAt), '会话 createdAt/updatedAt 为 ISO 8601 UTC 毫秒');
    check(conv?.members?.every((m) => Number.isInteger(m.id)), '会话成员 id 为正整数');
    check(conv?.lastMessage == null || isoUtcMillis(conv.lastMessage.createdAt), 'lastMessage createdAt 格式合法');
  }

}

try {
  await run();
} catch (error) {
  failures.push(`[fatal] ${error.stack ?? error.message}`);
  console.error(`\n致命错误：${error.stack ?? error.message}`);
} finally {
  for (const ws of sockets) {
    try {
      await ws.close();
    } catch {
      // ignore
    }
  }
}

console.log(`\n${'-'.repeat(60)}`);
console.log(`通过 ${passed} 项，失败 ${failures.length} 项，观察项 ${observations.length} 项。`);
for (const failure of failures) console.error(`  ✗ ${failure}`);
for (const obs of observations) console.log(`  · ${obs}`);
process.exit(failures.length === 0 ? 0 : 1);
