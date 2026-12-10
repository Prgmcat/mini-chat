#!/usr/bin/env node
/**
 * UI 冒烟用的常驻 Alice 对端：
 *  - 登录 alice 并保持一个 WS 连接（用于在线状态）；
 *  - 轮询 CMD_FILE（每行一个 JSON 命令），执行：
 *      {"op":"send","conversationId":7,"content":"..."}
 *      {"op":"close"}  关闭 WS（测试离线）
 *      {"op":"reconnect"} 重新连接 WS
 *  - 收到 message.new / presence 时输出一行 JSON（便于日志留证）。
 *
 * 运行：
 *   PORT=18791 CMD_FILE=<tmp>/peer-cmds.jsonl node qa/scripts/ui-peer.mjs
 */

import { randomUUID } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';

const PORT = Number(process.env.PORT ?? 18791);
const BASE = `http://127.0.0.1:${PORT}`;
const WS = `ws://127.0.0.1:${PORT}/ws`;
const CMD_FILE = process.env.CMD_FILE;
if (!CMD_FILE) {
  console.error('CMD_FILE is required');
  process.exit(2);
}

function log(event, data) {
  console.log(JSON.stringify({ at: new Date().toISOString(), event, ...data }));
}

async function login() {
  const res = await fetch(`${BASE}/api/auth/login`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ username: 'alice', password: '123456' }),
  });
  if (res.status !== 200) throw new Error(`login: ${res.status}`);
  return res.json();
}

let socket = null;
let token = '';
let offset = 0;
const pendingAcks = new Map();

function connect() {
  if (socket) return;
  socket = new WebSocket(`${WS}?token=${encodeURIComponent(token)}`);
  socket.addEventListener('open', () => log('ws_open', {}));
  socket.addEventListener('close', (event) => {
    log('ws_close', { code: event.code, reason: event.reason });
    socket = null;
  });
  socket.addEventListener('error', () => log('ws_error', {}));
  socket.addEventListener('message', (event) => {
    let msg;
    try {
      msg = JSON.parse(event.data);
    } catch {
      return;
    }
    if (msg.type === 'message.new') {
      const waiter = pendingAcks.get(msg.clientId);
      if (waiter) {
        pendingAcks.delete(msg.clientId);
        waiter(msg.message);
      }
      log('message_new', {
        id: msg.message.id,
        conversationId: msg.message.conversationId,
        senderId: msg.message.senderId,
        content: msg.message.content,
      });
    } else if (msg.type === 'presence.changed' || msg.type === 'presence.snapshot') {
      log(msg.type, msg);
    } else if (msg.type === 'error') {
      log('ws_error_event', msg);
    }
  });
}

function send(conversationId, content) {
  const clientId = `peer-${randomUUID()}`;
  return new Promise((resolve, reject) => {
    if (!socket || socket.readyState !== WebSocket.OPEN) {
      reject(new Error('socket not open'));
      return;
    }
    const timer = setTimeout(() => {
      pendingAcks.delete(clientId);
      reject(new Error('ack timeout'));
    }, 6000);
    pendingAcks.set(clientId, (message) => {
      clearTimeout(timer);
      resolve(message);
    });
    socket.send(JSON.stringify({ type: 'message.send', clientId, conversationId, content }));
  });
}

async function handleLine(line) {
  let cmd;
  try {
    cmd = JSON.parse(line);
  } catch {
    log('bad_command', { line });
    return;
  }
  try {
    if (cmd.op === 'send') {
      const message = await send(Number(cmd.conversationId), String(cmd.content));
      log('sent', { id: message.id, conversationId: message.conversationId });
    } else if (cmd.op === 'close' && socket) {
      socket.close(4000, 'qa-close');
      socket = null;
    } else if (cmd.op === 'reconnect') {
      connect();
    } else {
      log('unknown_op', cmd);
    }
  } catch (error) {
    log('command_failed', { error: error.message, cmd });
  }
}

async function main() {
  const auth = await login();
  token = auth.token;
  log('login', { userId: auth.user.id, nickname: auth.user.nickname });
  connect();
  log('ready', { pid: process.pid });

  if (existsSync(CMD_FILE)) offset = readFileSync(CMD_FILE).length;

  let buffer = '';
  setInterval(async () => {
    if (!existsSync(CMD_FILE)) return;
    const content = readFileSync(CMD_FILE, 'utf8');
    if (content.length <= offset) return;
    buffer += content.slice(offset);
    offset = content.length;
    let index;
    while ((index = buffer.indexOf('\n')) >= 0) {
      const line = buffer.slice(0, index).trim();
      buffer = buffer.slice(index + 1);
      if (line) await handleLine(line);
    }
  }, 200);
}

process.on('SIGTERM', () => {
  try {
    socket?.close(1000, 'terminated');
  } catch {
    // ignore
  }
  process.exit(0);
});

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
