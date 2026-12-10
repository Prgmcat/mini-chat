# mini-chat

自托管的轻量即时通讯 MVP：**Flutter 多端客户端 + Go / SQLite 服务端**。账号、联系人、私聊、群聊、实时消息、历史分页、未读与在线状态均已实现，面向个人或小团队在单机 / 局域网内快速搭建。

- 产品需求：[`docs/PRD.md`](docs/PRD.md)
- 通信协议（前后端唯一契约）：[`docs/protocol.md`](docs/protocol.md)

## 技术栈

| 部分 | 技术 |
| --- | --- |
| 客户端 | Flutter 3.16.8 / Dart 3.2.5、Riverpod、go_router、Dio、web_socket_channel |
| 服务端 | Go 1.22+（标准库 `net/http` + `gorilla/websocket`） |
| 数据库 | SQLite（`modernc.org/sqlite` 纯 Go 驱动，WAL） |
| 鉴权 | 用户名 + 密码，bcrypt，JWT（默认 7 天） |

## 目录结构

```text
mini-chat/
├─ app/                # Flutter 客户端（Windows / Android / Web）
│  ├─ lib/core/        # 配置、REST/WS 客户端、模型、校验
│  ├─ lib/features/    # 认证、会话、聊天、联系人、群聊、在线状态
│  └─ test/            # 单元 / 组件测试
├─ server/             # Go 后端
│  ├─ cmd/server/      # 服务入口
│  ├─ cmd/seed/        # 演示账号种子命令
│  ├─ internal/        # auth / config / httpapi / realtime / store / model
│  └─ data/            # SQLite 文件（运行时生成，已 gitignore）
├─ scripts/
│  └─ smoke.mjs        # 核心链路 HTTP + WebSocket 冒烟测试
├─ docs/
│  ├─ PRD.md
│  └─ protocol.md
└─ README.md
```

## 快速启动

### 1. 启动后端

```sh
cd server
go run ./cmd/seed                    # 幂等创建演示账号（一次性）

# 先构建到固定路径，再运行
go build -o bin/mini-chat-server.exe ./cmd/server
./bin/mini-chat-server.exe           # Windows PowerShell/CMD: .\bin\mini-chat-server.exe
```

> **Windows 提示**：`go run` 会把二进制编译到临时目录，每次路径都不同，Windows 防火墙会按可执行文件路径反复询问网络授权。建议按上面的方式先 `go build` 到固定路径，首次允许后不再重复提示。
>
> 生产/局域网部署可继续用 `go run ./cmd/server` 或直接运行构建产物；`server/bin/` 已被 `.gitignore` 忽略。

首次启动会自动建表。可用环境变量覆盖配置：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `PORT` | `8787` | HTTP / WebSocket 端口 |
| `JWT_SECRET` | `dev-secret-change-me` | JWT 密钥，**生产环境必须覆盖** |
| `DB_PATH` | `server/data/mini-chat.db` | SQLite 文件路径 |
| `TOKEN_TTL` | `7d` | JWT 有效期（支持 `12h`、`7d`） |

### 2. 演示账号

| 用户名 | 密码 | 昵称 |
| --- | --- | --- |
| `alice` | `123456` | Alice |
| `bob` | `123456` | Bob |
| `carol` | `123456` | Carol |

### 3. 启动客户端

Windows 桌面：

```sh
cd app
flutter pub get
flutter run -d windows --dart-define=API_BASE=http://127.0.0.1:8787
```

`API_BASE` 默认即为 `http://127.0.0.1:8787`，本机运行时也可省略。

Android 模拟器（访问宿主机使用 `10.0.2.2`，构建内已允许明文 HTTP）：

```sh
flutter run -d <android-emulator-id> --dart-define=API_BASE=http://10.0.2.2:8787
```

Web（Chrome）：

```sh
flutter run -d chrome --dart-define=API_BASE=http://127.0.0.1:8787
```

> Web 端 `flutter_secure_storage` 依赖浏览器安全上下文，请通过 `localhost` / `127.0.0.1` 或 HTTPS 访问。
> 客户端会由 `API_BASE` 自动推导 WebSocket 地址（`http → ws`，`https → wss`）。

## 测试与构建

后端：

```sh
cd server
go mod tidy
CGO_ENABLED=0 go build ./...
go vet ./...
go test ./...          # 覆盖认证、私聊、群聊、分页、已读、在线状态、WS 实时收发
```

客户端：

```sh
cd app
flutter pub get
flutter analyze        # 0 error
flutter test
flutter build windows --debug
```

### 核心链路冒烟测试

`scripts/smoke.mjs` 通过真实 HTTP + WebSocket 验证登录、用户列表、私聊幂等、实时收发、已读 / 未读、历史分页、群聊、presence 与 4001 关闭码。脚本使用 Node.js >= 22 内置的 `fetch` / `WebSocket`，无需安装依赖。

先按上文启动后端并执行 seed，然后：

```sh
node scripts/smoke.mjs
# 或指定地址：
BASE_URL=http://127.0.0.1:8787 node scripts/smoke.mjs
```

## MVP 范围与限制

- 仅文本消息；不包含图片 / 文件、已读回执、撤回 / 编辑、群管理、离线推送。
- 在线状态保存在服务端内存中，服务重启后清空。
- 客户端支持 Windows / Android / Web；iOS 需在 macOS 构建，暂不交付。
- 断线后客户端按指数退避重连，并通过 REST 补拉会话与当前会话消息，按消息 id 去重。

## 许可证

[MIT](LICENSE)
