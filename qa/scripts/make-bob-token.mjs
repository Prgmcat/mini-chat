#!/usr/bin/env node
/**
 * 生成一个与用户 8787 实例兼容的 Bob JWT。
 *
 * 用户 8787 服务进程的环境变量中没有 JWT_SECRET（已只读检查），因此使用
 * docs/protocol.md 的默认值 dev-secret-change-me；Bob 在其数据库中的 id=2。
 * 该 token 只写入 flutter_secure_storage，不发送给 8787。
 *
 *   OUT=<tmp>/bob-8787-token.txt node qa/scripts/make-bob-token.mjs
 */
import { createHmac } from 'node:crypto';
import { writeFileSync } from 'node:fs';

const OUT = process.env.OUT;
if (!OUT) {
  console.error('OUT is required');
  process.exit(2);
}
const secret = process.env.JWT_SECRET ?? 'dev-secret-change-me';
const now = Math.floor(Date.now() / 1000);
const header = { alg: 'HS256', typ: 'JWT' };
const payload = {
  username: 'bob',
  sub: '2',
  iat: now,
  exp: now + 7 * 24 * 3600,
};
const b64 = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
const signingInput = `${b64(header)}.${b64(payload)}`;
const signature = createHmac('sha256', secret).update(signingInput).digest('base64url');
const token = `${signingInput}.${signature}`;
writeFileSync(OUT, token);
// 不打印 token，只打印可核对的非敏感字段。
console.log(JSON.stringify({ sub: payload.sub, username: payload.username, exp: payload.exp, length: token.length }));
