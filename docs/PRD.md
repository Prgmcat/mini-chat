# mini-chat 产品需求文档（MVP）

- 版本：v1.0
- 日期：2026-12-10
- 状态：已确认，进入实现

## 1. 产品定位

mini-chat 是一个自托管的轻量即时通讯应用：Flutter 多端客户端 + Go/SQLite 服务端。面向个人或小团队，在单机或局域网即可运行，不依赖第三方云服务。

## 2. 已确认的产品决策

| 决策项 | 结论 |
| --- | --- |
| 客户端 | Flutter，首期目标 Windows 桌面、Android、Web；iOS 需 macOS 构建，暂不交付 |
| 服务端 | Go 1.22+（标准库 `net/http` + `gorilla/websocket`） |
| 数据库 | SQLite（`modernc.org/sqlite` 纯 Go 驱动，WAL 模式），文件存放 `server/data/` |
| 实时通信 | WebSocket（`@fastify/websocket`） |
| 鉴权 | 用户名 + 密码，bcrypt 哈希，JWT（7 天） |
| 登录方式 | 用户名 + 密码，注册时昵称必填；不做邮箱/第三方登录 |
| 群聊范围 | 只做建群 + 群内聊天；不做退群、踢人、解散、群公告 |
| UI 风格 | 简洁现代、类 Telegram；浅色主题、Material 3、中文界面 |
| Flutter 版本 | 保持本机 Flutter 3.16.8 / Dart 3.2.5，不升级；依赖锁定兼容版本 |
| 部署形态 | 本地/局域网自托管；开发环境 HTTP/WS，生产建议 HTTPS/WSS |

## 3. 用户与场景

- 个人开发者或小团队在局域网内快速搭建自己的聊天工具。
- 演示/教学场景：需要真实的多用户实时通信，但功能范围可控。
- 典型用户操作：注册账号 → 查看在线用户 → 发起私聊或建群 → 实时收发文本消息 → 离线后重连补拉消息。

## 4. MVP 功能范围

### P0（本期必须交付）

| 模块 | 功能 | 验收标准 |
| --- | --- | --- |
| 账号 | 注册、登录、登出、登录态持久化 | 注册后自动登录；重启客户端仍保持会话；密码错误有明确提示 |
| 用户 | 全量用户列表（不含自己）、在线状态 | 用户列表展示昵称与在线绿点；状态变化实时更新 |
| 私聊 | 选择用户发起一对一文本会话 | 重复发起同一用户复用已有会话；双方实时收到消息 |
| 群聊 | 创建群（群名 + 多选成员）、群内文本会话 | 创建者自动入群；成员实时收到群消息；聊天页可查看成员 |
| 会话 | 会话列表按最近消息排序、最后消息预览、未读数 | 收到新消息后会话置顶；未读数准确；打开会话后清零 |
| 消息 | 文本消息实时收发、历史分页、断线重连补拉 | 消息先落库后广播；重连后不丢消息、不重复显示 |
| 在线状态 | WS 连接即在线、断开即离线、状态广播 | 两端在线状态与连接状态一致 |

### P1（后续版本）

图片/文件消息、已读回执、消息撤回/编辑、@提醒、消息搜索、群主管理（踢人/解散/退群）、离线推送、多设备同步、深色主题。

### 明确不做

音视频通话、朋友圈/动态、端到端加密、跨服务器联邦、第三方登录、消息云同步。

## 5. 关键流程

1. **首次使用**：启动客户端 → 无有效 token → 注册或登录 → 进入主界面（会话列表）。
2. **发起私聊**：联系人 tab → 点击用户 → 服务端创建或复用 DM → 进入聊天页。
3. **创建群聊**：新建群 → 输入群名 + 多选成员 → 创建成功 → 进入群聊。
4. **实时收发**：输入消息 → 客户端乐观显示（pending）→ 服务端落库 → 广播给会话内在线成员 → 发送方按 `clientId` 确认。
5. **历史与未读**：进入会话 → 拉取最近 30 条 → 上滑加载更早历史 → 上报已读位置 → 会话未读清零。
6. **断线恢复**：WS 断开 → 指数退避重连 → 重新拉取会话列表与当前会话最新消息 → 按消息 id 去重。

## 6. 非功能需求

- **可靠性**：消息先持久化再广播；客户端消息去重；断线后可补拉。
- **安全**：密码 bcrypt 哈希；JWT 密钥来自环境变量；登录限流；输入长度与格式校验。
- **性能**：MVP 规模 ≤ 100 用户、单会话历史按 30 条分页；SQLite 足以支撑。
- **兼容性**：Windows 桌面优先，Android 与 Web 可构建运行。
- **可维护性**：前后端目录分离；协议集中记录在 `docs/protocol.md`；关键逻辑有测试。

## 7. 技术架构

```text
Flutter Client (Windows / Android / Web)
  │  REST (auth / conversations / history / read)
  │  WebSocket (message.new / presence / heartbeat)
  ▼
Go 1.22+ (net/http + gorilla/websocket)
  │  JWT auth / 手写参数校验 / 内存限流
  ▼
SQLite (WAL) — users / conversations / conversation_members / messages
```

详细接口、数据模型、错误码与 WebSocket 事件见 [`docs/protocol.md`](protocol.md)。

## 8. 数据模型（概要）

- `users`：id、username（唯一）、password_hash、nickname、avatar_color、created_at
- `conversations`：id、type（dm/group）、name、dm_key（唯一，私聊去重）、created_by、created_at
- `conversation_members`：conversation_id、user_id、joined_at、last_read_message_id
- `messages`：id、conversation_id、sender_id、type（text）、content、created_at

在线状态保存在服务端内存中，不落库。

## 9. 目录结构

```text
mini-chat/
├─ app/                # Flutter 客户端
├─ server/             # Go 后端
│  ├─ src/
│  └─ data/            # SQLite 文件（gitignore）
├─ docs/
│  ├─ PRD.md
│  └─ protocol.md
├─ scripts/            # 辅助脚本（联调、冒烟）
└─ README.md
```

## 10. 里程碑与分工

| 阶段 | 内容 | 负责 |
| --- | --- | --- |
| M0 | PRD、协议契约、仓库初始化 | 协调者 |
| M1 | Go/SQLite 后端（REST + WebSocket + e2e 测试） | 后端 agent |
| M2 | Flutter 客户端（认证、会话、聊天、群聊、在线状态） | 客户端 agent |
| M3 | 分支合并、端到端联调、修复契约偏差 | 协调者 + 集成 agent |
| M4 | 构建验证（Windows debug/APK 可选）、README、演示账号 | 集成 agent |

## 11. 整体验收标准

1. 后端 `go test ./...` 全绿，覆盖认证、私聊、群聊、消息分页、已读、在线状态与 WS 实时收发。
2. Flutter 端 `flutter analyze` 无 error、`flutter test` 全绿、`flutter build windows --debug` 成功。
3. 两个客户端用不同账号登录后，能看到彼此在线，私聊消息实时到达，在线状态实时变化。
4. 第三个账号可被拉入群聊并实时收到群消息。
5. 断开一端网络/关闭客户端期间产生的消息，在重连后能补拉显示且不重复。
6. README 提供一条可复现的本地启动路径与演示账号。
