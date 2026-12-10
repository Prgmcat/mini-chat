#!/usr/bin/env node
/**
 * 观察项探针：服务端是否对重复 clientId 做去重（protocol v1.1 称其为“幂等标识”）。
 * 仅用于 v1.1 复核报告，不属于通过/失败断言。
 *
 *   CONV=1 PORT=18791 node qa/scripts/v11-idempotency-probe.mjs
 */
const PORT = Number(process.env.PORT ?? 18791);
const CONV = Number(process.env.CONV ?? 1);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;

async function main() {
  const login = await fetch(`${BASE}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ username: 'alice', password: '123456' }),
  });
  if (login.status !== 200) throw new Error(`login ${login.status}`);
  const { token } = await login.json();

  const socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  const clientId = `dup-${Date.now()}`;
  const ids = [];
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('timeout')), 8000);
    socket.addEventListener('open', () => {
      for (let i = 0; i < 2; i += 1) {
        socket.send(
          JSON.stringify({
            type: 'message.send',
            clientId,
            conversationId: CONV,
            content: `duplicate clientId probe ${i}`,
          }),
        );
      }
    });
    socket.addEventListener('error', () => reject(new Error('ws error')));
    socket.addEventListener('message', (event) => {
      const msg = JSON.parse(event.data);
      if (msg.type === 'message.new' && msg.clientId === clientId) {
        ids.push(msg.message.id);
        if (ids.length === 2) {
          clearTimeout(timer);
          resolve();
        }
      }
    });
  });
  socket.close(1000, 'done');

  const history = await fetch(`${BASE}/api/conversations/${CONV}/messages?limit=100`, {
    headers: { Authorization: `Bearer ${token}` },
  });
  const data = await history.json();
  const matches = (data.messages ?? []).filter((m) => m.clientId === clientId);
  console.log(
    JSON.stringify({
      clientId,
      deliveredIds: ids,
      historyMatches: matches.map((m) => ({ id: m.id, content: m.content })),
      deduplicated: matches.length === 1,
    }),
  );
  await new Promise((resolve) => setTimeout(resolve, 200));
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
