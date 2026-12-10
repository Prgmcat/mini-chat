#!/usr/bin/env node
/**
 * 以 alice 身份通过指定端口发送一条消息（用于在客户端断线期间制造消息）。
 *   PORT=18792 CONV=9 CONTENT="offline msg" node qa/scripts/send-once.mjs
 */
const PORT = Number(process.env.PORT ?? 18792);
const CONV = Number(process.env.CONV);
const CONTENT = process.env.CONTENT ?? 'offline message';
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;

async function main() {
  const res = await fetch(`${BASE}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ username: 'alice', password: '123456' }),
  });
  if (res.status !== 200) throw new Error(`login ${res.status}`);
  const { token } = await res.json();
  const socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  const result = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('timeout')), 8000);
    const clientId = `offline-${Date.now()}`;
    socket.addEventListener('open', () => {
      socket.send(JSON.stringify({ type: 'message.send', clientId, conversationId: CONV, content: CONTENT }));
    });
    socket.addEventListener('error', () => reject(new Error('ws error')));
    socket.addEventListener('message', (event) => {
      const msg = JSON.parse(event.data);
      if (msg.type === 'message.new' && msg.clientId === clientId) {
        clearTimeout(timer);
        resolve(msg.message);
      }
    });
  });
  console.log(JSON.stringify({ id: result.id, conversationId: result.conversationId, content: result.content }));
  socket.close(1000, 'done');
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
