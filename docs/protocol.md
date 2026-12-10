# mini-chat 通信协议 v1.2

- 日期：2026-12-10
- 适用范围：`server/` 后端与 `app/` Flutter 客户端
- 本文件是前后端唯一契约。实现与本文不一致时以本文为准；确需变更必须先更新本文。
- v1.2 变更：明确 `clientId` 为发送者维度的幂等键；服务端按 `(senderId, clientId)` 去重；客户端消解同时限定 `senderId`。
- v1.1 变更：`Message` 对象增加 `clientId`，服务端持久化并在 REST 历史与 WS 广播中返回，供客户端精确消解乐观消息。

## 1. 通用约定

| 项 | 约定 |
| --- | --- |
| HTTP Base | `http://<host>:8787`，端口可用环境变量 `PORT` 覆盖 |
| WebSocket | `ws://<host>:8787/ws?token=<jwt>` |
| 编码 | 请求/响应均为 `application/json; charset=utf-8` |
| 鉴权 | `Authorization: Bearer <jwt>`（除注册、登录、健康检查外全部需要） |
| 用户 id | 正整数 |
| 时间 | ISO 8601 UTC 字符串，例如 `2026-12-10T08:30:00.000Z` |
| 消息 id | 服务端自增正整数，全局单调递增 |
| 请求体上限 | 64 KB |

### 1.1 错误响应

```json
{ "error": { "code": "INVALID_REQUEST", "message": "human readable" } }
```

| HTTP | code | 含义 |
| --- | --- | --- |
| 400 | `INVALID_REQUEST` | 参数缺失、格式或长度不合法 |
| 401 | `UNAUTHORIZED` | 未登录、token 无效或过期 |
| 401 | `INVALID_CREDENTIALS` | 用户名或密码错误 |
| 403 | `FORBIDDEN` | 无权限执行该操作 |
| 404 | `NOT_FOUND` | 资源不存在，或当前用户无权看到该资源 |
| 409 | `USERNAME_TAKEN` | 用户名已存在 |
| 429 | `RATE_LIMITED` | 请求过于频繁 |
| 500 | `INTERNAL` | 服务端内部错误 |

### 1.2 输入约束

| 字段 | 规则 |
| --- | --- |
| `username` | 3–20 位，仅 `[A-Za-z0-9_]`，大小写不敏感唯一 |
| `password` | 6–64 位任意字符 |
| `nickname` | 去除首尾空格后 1–20 字符 |
| 群名 `name` | 去除首尾空格后 1–30 字符 |
| 消息 `content` | 去除首尾空格后 1–2000 字符 |
| `clientId` | 非空字符串，≤ 64 字符，客户端生成（推荐 UUID）。同一发送者内唯一，作为消息发送的幂等键，不得跨会话复用 |

服务端对字符串统一做 trim 后再校验与存储。

## 2. 对象模型

### 2.1 User

```json
{
  "id": 1,
  "username": "alice",
  "nickname": "Alice",
  "avatarColor": "#5B8DEF",
  "online": true
}
```

- `avatarColor`：注册时由服务端根据用户名稳定生成的十六进制颜色，客户端用作头像底色。
- `online`：由当前 WS 连接计算；REST 返回时为请求时刻的快照。
- 任何响应都不返回 `password_hash`。

### 2.2 Message

```json
{
  "id": 101,
  "conversationId": 7,
  "senderId": 1,
  "senderNickname": "Alice",
  "senderAvatarColor": "#5B8DEF",
  "type": "text",
  "content": "你好",
  "createdAt": "2026-12-10T08:30:00.000Z",
  "clientId": "7d0b..."
}
```

- MVP 只支持 `type = "text"`。
- `clientId`：发送方通过 WS `message.send` 提交的幂等标识。服务端按 `(senderId, clientId)` 去重并持久化，同一键重复发送不会产生新消息；REST 历史消息与 WS 广播都会返回该字段；历史数据或非客户端来源的消息可能为 `null`。
- WS `message.new` 顶层的 `clientId` 与 `message.clientId` 相同（兼容旧客户端），客户端应优先使用 `message.clientId`。
- `senderNickname`、`senderAvatarColor` 为服务端冗余填充，便于客户端直接渲染。

### 2.3 Conversation

```json
{
  "id": 7,
  "type": "dm",
  "name": null,
  "members": [ { "id": 1, "username": "alice", "nickname": "Alice", "avatarColor": "#5B8DEF", "online": true } ],
  "lastMessage": { "id": 101, "conversationId": 7, "senderId": 1, "senderNickname": "Alice", "senderAvatarColor": "#5B8DEF", "type": "text", "content": "你好", "createdAt": "2026-12-10T08:30:00.000Z", "clientId": "7d0b..." },
  "unreadCount": 0,
  "updatedAt": "2026-12-10T08:30:00.000Z",
  "createdAt": "2026-12-10T08:00:00.000Z"
}
```

- `type`：`"dm"` 或 `"group"`。
- `name`：群聊为群名；私聊为 `null`，客户端用对方昵称展示。
- `members`：包含所有成员（含自己），按 `joined_at` 升序。
- `lastMessage`：无消息时为 `null`。
- `unreadCount`：当前用户视角下，`id > last_read_message_id` 且 `sender_id != 当前用户` 的消息数。
- `updatedAt`：有消息时取最后一条消息的 `createdAt`，否则取会话 `createdAt`；会话列表按它降序。

## 3. HTTP API

### 3.1 健康检查与认证

#### GET `/health`

无需鉴权。`200`

```json
{ "ok": true }
```

#### POST `/api/auth/register`

无需鉴权。请求：

```json
{ "username": "alice", "password": "123456", "nickname": "Alice" }
```

- 成功：`201`

```json
{ "token": "<jwt>", "user": { "id": 1, "username": "alice", "nickname": "Alice", "avatarColor": "#5B8DEF", "online": false } }
```

- 用户名已存在：`409 USERNAME_TAKEN`
- 参数不合法：`400 INVALID_REQUEST`

#### POST `/api/auth/login`

无需鉴权。请求：

```json
{ "username": "alice", "password": "123456" }
```

- 成功：`200`，响应结构同注册。
- 用户名不存在或密码错误：`401 INVALID_CREDENTIALS`（两者不区分）。
- 登录限流触发：`429 RATE_LIMITED`。

#### GET `/api/me`

需要鉴权。`200`

```json
{ "user": { "id": 1, "username": "alice", "nickname": "Alice", "avatarColor": "#5B8DEF", "online": true } }
```

token 无效：`401 UNAUTHORIZED`。

### 3.2 用户

#### GET `/api/users`

需要鉴权。返回除当前用户外的全部用户，按 `id` 升序：

```json
{ "users": [ { "id": 2, "username": "bob", "nickname": "Bob", "avatarColor": "#E8833A", "online": true } ] }
```

### 3.3 会话

#### GET `/api/conversations`

需要鉴权。返回当前用户参与的全部会话，按 `updatedAt` 降序：

```json
{ "conversations": [ /* Conversation[] */ ] }
```

#### GET `/api/conversations/:id`

需要鉴权。返回单个会话（含成员、最后消息、未读数）：

```json
{ "conversation": { /* Conversation */ } }
```

非成员或不存在：`404 NOT_FOUND`。

#### POST `/api/conversations/dm`

需要鉴权。请求：

```json
{ "userId": 2 }
```

- 若两人之间已有 DM，直接返回该会话：`200`
- 否则创建：`201`
- 响应：`{ "conversation": { /* Conversation */ } }`
- 目标用户不存在或等于自己：`400 INVALID_REQUEST`

#### POST `/api/conversations/group`

需要鉴权。请求：

```json
{ "name": "项目讨论", "memberIds": [2, 3] }
```

- 创建者自动成为成员；`memberIds` 中若包含创建者本人则忽略。
- `memberIds` 不能包含重复 id，且至少包含 1 个其他合法用户；重复或不存在的用户 id 报 `400 INVALID_REQUEST`。
- 成功：`201`，响应 `{ "conversation": { /* Conversation */ } }`

#### GET `/api/conversations/:id/messages`

需要鉴权，且必须是会话成员。查询参数：

| 参数 | 说明 |
| --- | --- |
| `beforeId` | 可选。返回 id 严格小于该值的消息；省略时返回最新一页 |
| `limit` | 可选。默认 30，范围 1–100 |

响应按 `id` **升序**（旧 → 新）：

```json
{ "messages": [ /* Message[] */ ], "hasMore": true }
```

- `hasMore = true` 表示在返回的第一条消息之前还有更早的消息。
- 非成员或会话不存在：`404 NOT_FOUND`。

#### POST `/api/conversations/:id/read`

需要鉴权，且必须是会话成员。请求：

```json
{ "messageId": 101 }
```

- 将 `last_read_message_id` 更新为 `max(当前值, messageId)`。
- `messageId` 必须属于该会话，否则 `400 INVALID_REQUEST`。
- 成功：`204`，无响应体。

## 4. WebSocket

### 4.1 连接

```text
ws://<host>:8787/ws?token=<jwt>
```

- token 缺失、无效或过期：服务端接受连接后立即以 **close code 4001**（reason `unauthorized`）关闭。
- 连接成功即视为该用户在线。
- 同一用户允许多个连接；最后一个连接断开时才视为离线。

### 4.2 服务端 → 客户端事件

连接建立后，服务端立即发送在线快照：

```json
{ "type": "presence.snapshot", "userIds": [1, 2, 3] }
```

在线状态变化时广播给所有其他在线连接：

```json
{ "type": "presence.changed", "userId": 2, "online": true }
```

新消息广播给会话内所有在线成员（包括发送者的其他连接）：

```json
{
  "type": "message.new",
  "clientId": "7d0b...",
  "message": {
    "id": 101,
    "conversationId": 7,
    "senderId": 1,
    "senderNickname": "Alice",
    "senderAvatarColor": "#5B8DEF",
    "type": "text",
    "content": "你好",
    "createdAt": "2026-12-10T08:30:00.000Z",
    "clientId": "7d0b..."
  }
}
```

- 顶层 `clientId` 原样回传发送方提交的值；`message.clientId` 为权威值，两者相同。发送方据此把乐观消息替换为服务端消息，接收方忽略该字段。

心跳响应：

```json
{ "type": "pong" }
```

错误（不断开连接）：

```json
{ "type": "error", "code": "INVALID_REQUEST", "message": "content is required", "clientId": "7d0b..." }
```

`code` 取值：`INVALID_REQUEST`、`FORBIDDEN`、`NOT_FOUND`、`RATE_LIMITED`、`INTERNAL`。`clientId` 在能关联到发送消息时回传。

### 4.3 客户端 → 服务端事件

发送消息：

```json
{ "type": "message.send", "clientId": "7d0b...", "conversationId": 7, "content": "你好" }
```

- 校验：是会话成员；content 满足 1.2；clientId 合法。
- 服务端按 `(senderId, clientId)` 查找已有消息：
  - 不存在：写入 SQLite（含 `client_id`），分配自增消息 id，然后向会话内所有在线成员广播 `message.new`。
  - 已存在且属于同一会话：**不新建、不向其他成员重复广播**；只向发送者的在线连接回发 `message.new`（消息体为已存在的记录，`clientId` 相同），用于确认丢失后的重试。
  - 已存在但属于其他会话：返回 `error`，`code = INVALID_REQUEST`（clientId 不得跨会话复用），不落库。
- 发送失败只回 `error`，不落库。

心跳：

```json
{ "type": "ping" }
```

客户端每 25 秒发送一次。服务端回复 `pong`；若 75 秒未收到任何客户端帧，服务端可关闭该连接。

未知 `type`：返回 `{ "type": "error", "code": "INVALID_REQUEST", "message": "unknown event" }`。

### 4.4 重连与补拉

- 服务端不缓存离线期间的消息推送。消息只保证已持久化。
- 客户端断线后指数退避重连：1s、2s、4s……最大 30s，加随机抖动。
- 重连成功后：
  1. `GET /api/conversations` 刷新会话列表与未读数；
  2. 对当前打开的会话，按已有最大消息 id 补拉（用 `beforeId` 分页拉取缺失区间，或直接拉最新一页后按 id 去重）；
  3. 按消息 `id` 去重，按 `id` 升序渲染。
- 自己发出的消息若在断线期间未收到确认，重连后以服务端历史为准。
- 消解本地 pending 消息时，按 `(senderId, clientId)` 与服务端历史做精确匹配（本地 pending 的发送者必须是当前用户；每条服务端消息最多消费一条本地消息）。仅当历史消息的 `clientId` 为 `null`（旧数据）时，才退化为“同发送者 + 同内容 + 5 分钟内”的一对一近似匹配；不得让带 `clientId` 的本地消息匹配 `clientId` 为 `null` 的历史消息，也不得匹配不同 `senderId` 的消息。

## 5. 数据模型（SQLite）

```sql
users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE COLLATE NOCASE,
  password_hash TEXT NOT NULL,
  nickname TEXT NOT NULL,
  avatar_color TEXT NOT NULL,
  created_at TEXT NOT NULL
);

conversations (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL CHECK (type IN ('dm', 'group')),
  name TEXT,
  dm_key TEXT UNIQUE,          -- 私聊：min(userA,userB) || ':' || max(userA,userB)
  created_by INTEGER NOT NULL REFERENCES users(id),
  created_at TEXT NOT NULL
);

conversation_members (
  conversation_id INTEGER NOT NULL REFERENCES conversations(id),
  user_id INTEGER NOT NULL REFERENCES users(id),
  joined_at TEXT NOT NULL,
  last_read_message_id INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (conversation_id, user_id)
);

messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  conversation_id INTEGER NOT NULL REFERENCES conversations(id),
  sender_id INTEGER NOT NULL REFERENCES users(id),
  type TEXT NOT NULL DEFAULT 'text',
  content TEXT NOT NULL,
  client_id TEXT,              -- 发送方幂等标识；旧数据为 NULL
  created_at TEXT NOT NULL
);

CREATE INDEX idx_messages_conversation_id ON messages(conversation_id, id);
CREATE INDEX idx_members_user ON conversation_members(user_id);
CREATE UNIQUE INDEX idx_messages_sender_client
  ON messages(sender_id, client_id) WHERE client_id IS NOT NULL;
```

服务启动时自动建表；启用 `PRAGMA journal_mode = WAL` 与 `PRAGMA foreign_keys = ON`。对已有数据库，启动时须检测并执行 `ALTER TABLE messages ADD COLUMN client_id TEXT`（仅在列不存在时），随后建立 `(sender_id, client_id)` 唯一索引。

迁移不得删除用户消息：若旧库存在重复 `(sender_id, client_id)` 导致唯一索引无法建立，记录警告并跳过该索引，但写入路径仍须用事务/查找保证幂等。

## 6. 服务端配置

| 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8787` | HTTP/WS 端口 |
| `JWT_SECRET` | `dev-secret-change-me` | JWT 签名密钥；生产必须覆盖 |
| `DB_PATH` | `server/data/mini-chat.db` | SQLite 文件路径 |
| `TOKEN_TTL` | `7d` | JWT 有效期 |

- JWT payload 至少包含 `sub`（用户 id）与 `username`。
- 开发环境允许所有来源的 CORS（Flutter Web 需要）。
- 登录/注册接口按 IP 限流（建议 20 次/分钟）。

## 7. 演示数据

后端提供 seed 命令（`go run ./cmd/seed`），幂等创建：

| 用户名 | 密码 | 昵称 |
| --- | --- | --- |
| `alice` | `123456` | Alice |
| `bob` | `123456` | Bob |
| `carol` | `123456` | Carol |

不预建会话，联调时由客户端发起。
