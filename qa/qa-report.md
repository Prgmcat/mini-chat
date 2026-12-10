# mini-chat MVP 独立 QA 测试报告

- 日期：2026-12-10
- 测试分支 / commit：`Prgmcat/qa` @ `3ce6f06`（已 `git merge --ff-only main`，包含 `4d4f2ee`、`4e67d38`、`3ce6f06`）
- 工作区：`C:\Users\Prgmcat\orca\workspaces\mini-chat\qa`（独立 worktree）
- 被测范围：`server/` Go 后端、`app/` Flutter 客户端、`docs/protocol.md` 契约一致性
- 约束：不影响用户正在使用的 `8787` 后端与其客户端；QA 后端使用 `18791` + 临时 SQLite；只提交 `qa/` 下的文件

## 1. 环境与版本

| 项 | 版本 / 值 |
| --- | --- |
| OS | Windows 11 Home 10.0.26300 |
| Go | go1.27.0 windows/amd64 |
| Flutter | 3.16.8（framework 67457e669f） |
| Dart | 3.2.5 |
| Node.js | v24.14.1（内置 fetch / WebSocket） |
| 被测 commit | `3ce6f06b`（`fix(app): harden chat page lifecycle and active conversation stack`） |
| QA 后端 | `PORT=18791`、`DB_PATH=<temp>/qa.db`、`JWT_SECRET=qa-secret` |
| QA 工具 | Node 脚本 + Orca computer（Windows UIA） |

用户 `8787` 实例仅在测试前做过只读检查（进程环境、原仓库 `server/data` 的 SQLite 用户表），未停止、重启、登录或发送请求。

## 2. 测试矩阵

### 2.1 后端

| 项目 | 结果 | 证据 |
| --- | --- | --- |
| `go mod tidy` | pass（仅行尾差异，已还原，无依赖变更） | 工作区保持 clean |
| `CGO_ENABLED=0 go build ./...` | pass | 退出码 0 |
| `go vet ./...` | pass | 退出码 0 |
| `go test -count=1 ./...` | pass | `ok mini-chat/server/internal/httpapi 3.485s`；`qa/logs/go-test-final.log` |
| seed + 启动（18791 / 临时 DB） | pass | `qa/logs/seed-final.log`、`qa/logs/server-final.log`；服务端日志无 panic/error |
| `scripts/smoke.mjs`（真实 HTTP + WS） | pass 39/39 | `qa/logs/smoke-final.log` |
| 对抗性 / 边界脚本（`qa/scripts/adversarial.mjs`） | pass 176/176，3 条观察 | `qa/logs/adversarial-final.log` |
| 登录 / 注册限流（`qa/scripts/rate-limit.mjs`） | pass 9/9 | `qa/logs/rate-limit-final.log` |

对抗性测试覆盖：

- 鉴权：无 / 畸形 / 伪造 / `alg=none` / HS512 / 过期 / 缺 `exp` / 非数字或不存在 `sub` 的 JWT；受保护 REST 端点逐一验证；WS 无效 token 关闭码 4001。
- IDOR：非成员读会话、读历史、标记已读、WS 发消息；未授权消息不落库。
- 注册/登录：长度边界、大小写唯一、首尾空格 trim、非法字符、Unicode 密码、空/畸形/超 64KB body、错误密码、不存在用户。
- 私聊：自聊 / 不存在 / 0 / 负数 / 浮点 / 字符串 `userId`；10 路并发双向建 DM 仅一次 201 且复用同一会话。
- 群聊：创建者自动入群、忽略本人、重复/不存在/空/非法成员、群名 trim 与 1/30/31 字符边界。
- 消息：`limit` 1/2/3/30/100/0/101/-1/abc/1.5；`beforeId` 边界、严格小于、顺序、`hasMore`；非成员 404。
- 未读/已读：自己消息不计未读、跨会话独立、回退已读不减少、跨会话 messageId 拒绝、群未读。
- Presence：同用户双连接只广播一次上线；关一个不广播离线；关最后一个离线；REST online 与快照一致。
- WS 事件：ping/pong、未知 type、非法 JSON、缺 type、clientId 缺失/空/64/65 字符、content 空白/2000/2001、conversationId 0/负数/不存在/非成员、同用户多连接均收到消息。
- 契约：错误 envelope、Content-Type、CORS preflight、未知路由、ID/时间格式、`password_hash` 不泄漏、会话排序。

限流验证：前 20 次登录 401，第 21 次 `429 RATE_LIMITED`，等待 3.2s 后恢复；注册同样在 20 次内不触发、第 21 次 429。

### 2.2 客户端（Flutter）

| 项目 | 结果 | 证据 |
| --- | --- | --- |
| `flutter pub get` | pass | `qa/logs/flutter-pub-get-3ce6f06.log` |
| `flutter analyze` | pass，0 issue | `qa/logs/flutter-analyze-3ce6f06.log` |
| `flutter test` | pass 59/59 | `qa/logs/flutter-test-3ce6f06.log` |
| `flutter test test/chat_lifecycle_test.dart` | pass 6/6 | `qa/logs/chat-lifecycle-test.log` |
| `flutter build windows --debug` | pass | `Built build\windows\x64\runner\Debug\mini_chat.exe`；`qa/logs/flutter-build-3ce6f06.log` |

`3ce6f06` 的生命周期回归（6 项）全部通过，覆盖：dispose 阶段不修改 provider、延迟 leave 不误清后进入会话、A→B→A 恢复栈顶、卸载后实时消息被忽略、重复 enter 去重。

### 2.3 客户端 UI 冒烟（真实构建产物 + 18791 后端）

按协调者要求只使用后台 UIA 元素操作，未使用 `--restore-window`，未使用坐标点击 / 拖动。

已覆盖：

| 流程 | 结果 | 证据 |
| --- | --- | --- |
| 无效 token 启动处理 | pass：用 18791 拒绝旧 token，显示登录页并清空本地 token（storage 变为 `{}`） | UIA 树；storage 校验 |
| 登录态持久化 / 自动登录 | pass：写入合法 Bob token 后启动直接进入首页并显示 Bob | UIA 树（`Bob` + 会话列表） |
| 会话列表 / 最后消息 / 未读徽标 | pass：DM、群聊、历史 smoke 群均显示预览与未读数（1/2/…） | UIA 树 |
| 实时消息更新会话列表与未读 | pass：Alice WS 发群消息后预览更新、未读 1→2；DM 同样 1→2 | 消息 id 48/49；UIA 树 |
| 断线重连 | pass：停 18791 → 重启，客户端 WS 自动重连（Alice 侧看到 Bob 重新 online） | `qa/logs/ui-peer.log` |
| 断线期间消息补拉（列表级） | pass：18791 停机期间通过 18792 写入群消息 id 51；客户端重连后列表刷新显示该消息、未读 3→4 | `qa/logs/offline-pull.log`、UIA 树 |
| 新建群页面 | pass：FAB 进入；群名输入框、成员列表、`已选 0 人` 正确 | UIA 树 |
| 群成员多选 | pass：勾选 Alice/Carol 后 `已选 1/2 人`、按钮文案同步 | UIA 树 |
| 登录/注册空表单校验 | pass：三个字段分别提示“请输入用户名/密码/昵称” | UIA 树 |
| 密码显示/隐藏切换 | pass：按钮从“显示密码”变为“隐藏密码” | UIA 树 |
| 退出登录 | pass：更多 → 退出登录 → 确认弹窗 → 返回登录页，storage 清空 | UIA 树、storage 校验 |
| 重新启动后的自动登录 | pass：写入 token 重启后直接回首页 Bob | UIA 树 |

未覆盖 / blocked（后台输入能力限制，非产品失败）：

| 流程 | 原因 |
| --- | --- |
| 在 UI 中输入用户名/密码/昵称、消息内容、群名 | Flutter 文本框不支持 UIA `SetValue` / 元素级 `type-text`；`click` 文本框需要真实鼠标（Windows `background_unavailable`）。按约定未切前台、未发送键盘事件 |
| 切换“联系人”Tab、点击会话/联系人行 | NavigationBar / InkWell 行无 Invoke/Select/Toggle，后台点击被拒绝 |
| 打开聊天页后的收发消息、已读清零、聊天页级 `_syncAfterReconnect` 补拉 | 依赖打开会话行和文本输入 |
| 联系人 Tab 的在线绿点与在线状态 UI | 同上，无法切换到联系人 Tab |
| 注册/登录成功路径、错误密码 UI 提示、建群提交 | 依赖文本输入 |
| 双客户端 GUI 互聊 | 只启动了 1 个 GUI 实例；对端 Alice 使用 Node WS（后端与实时链路均已验证） |

**共享 token 恢复**：UI 无法输入，因此未通过 UI 执行 `bob / 123456` 登录。最终写入 flutter_secure_storage 的是本地签发的 Bob JWT（`sub=2`、`username=bob`、7 天有效），使用 `docs/protocol.md` 默认密钥 `dev-secret-change-me` 签名，并已在本地校验 `signatureValid=true`。用户 `8787` 进程环境变量中没有 `JWT_SECRET`（只读检查），因此该 token 与用户实例兼容；未向 8787 发送任何请求。用户下次启动客户端应自动以 Bob 登录。

### 2.4 契约一致性

| 检查 | 结果 |
| --- | --- |
| HTTP 状态码 / 错误码（400/401/403/404/409/429/500） | 与 `docs/protocol.md` 一致 |
| 对象字段（User / Message / Conversation） | 一致；不返回 `password_hash` |
| 时间格式 ISO 8601 UTC 毫秒 | 一致（正则校验通过） |
| 消息顺序、`hasMore`、`beforeId`/`limit` | 一致 |
| 未读定义（`id > last_read` 且非本人） | 一致 |
| WS 事件与 4001 | 一致 |
| 错误 envelope `{error:{code,message}}` | 一致 |
| 错误 method | 观察项：`GET /api/auth/login` 返回 404（协议未规定 405） |
| 请求 JSON 严格性 | 观察项：首个 JSON 之后的多余内容被忽略 |
| WS 帧类型 | 观察项：二进制帧内 JSON 也被当作事件处理 |

## 3. 缺陷列表

本次未发现 P0（崩溃/数据错误）或 P1（核心功能异常）。以下为 P2。

### P2-1 注册等接口接受 JSON 后附加的任意内容

- 归属：`server/`
- 严重级别：P2（输入校验宽松，无已知数据破坏）
- 复现：
  1. `POST /api/auth/register`，body 为合法 JSON 后拼接 `{"extra":1}`，例如
     `{"username":"...","password":"123456","nickname":"Tail"}{"extra":1}`
  2. 观察响应。
- 预期：非法 JSON 文档 → `400 INVALID_REQUEST`
- 实际：`201`，用户被创建。
- 证据：`qa/logs/adversarial-final.log` 观察项“注册请求 JSON 后附加内容: status=201”；`server/internal/httpapi/server.go:151-154` 仅调用 `Decoder.Decode` 一次，未检查 `Decode` 后的 EOF。
- 影响：协议要求请求体为 JSON；宽松解析不直接造成越权，但会隐藏客户端/代理拼接错误。
- 建议：`Decode` 后再 `Decode(&struct{}{})`，要求返回 `io.EOF`。

### P2-2 重连补拉时，相同文本的多条本地 pending 消息可能被一次性丢弃

- 归属：`app/`（Flutter agent）
- 严重级别：P2（断线边缘场景；消息未落库时用户可能看不到失败气泡）
- 代码位置：`app/lib/features/chat/chat_controller.dart:299-323`（`_reconcileLocalWithServer`）
- 复现（静态路径）：
  1. 断线期间对同一会话连续发送两条内容完全相同的消息（例如两条 `ok`），本地产生两个不同 `clientId` 的 pending 气泡；
  2. 其中一条实际已落库、另一条未落库（发送侧无法确认）；
  3. 重连后 `_syncAfterReconnect` 拉到服务端历史，`_reconcileLocalWithServer` 对每条本地消息执行“同发送者 + 同内容 + 5 分钟内”的模糊匹配；
  4. 两条本地消息都匹配同一条服务端消息，均被移除。
- 预期：只移除确实对应服务端记录的那一条；未落库的那条应保留为 failed/pending 以便重试。
- 实际（按代码推导）：两条都被视为已确认并移除。
- 证据：代码中 `matched = server.any(...)` 没有一对一消费 / clientId 关联；`qa/logs` 中无 UI 复现（文本输入受后台限制），属静态审查发现。
- 建议：为每条服务端消息维护已匹配集合，或仅在没有 `clientId` 的历史消息上做一次一对一匹配；优先使用 `clientId`。

## 4. 契约观察与待确认项（不计入缺陷）

1. **错误 HTTP method 返回 404**：`GET /api/auth/login` → `404 NOT_FOUND`（`Allow` 头为空）。协议没有规定 405，因此不算违约；若希望更标准可调整路由。
2. **WS 接受二进制帧**：向 `/ws` 发送二进制 JSON 帧会得到 `pong`。协议只描述 JSON 事件，未明确必须为 text frame；实现用 `ReadMessage` 忽略帧类型（`server/internal/httpapi/ws.go:213-219`）。建议收紧为 text frame 或明确写入协议。
3. **限流桶按来源 IP**：本机通过 `127.0.0.2/.3/...` 访问同一服务时，服务端看到的 RemoteAddr 被归并为同一回环地址，因此注册/登录额度共享；这是测试环境特性，不是产品缺陷。登录与注册使用独立桶。
4. **APP 消息长度计数**：服务端与 `validators.dart` 按 Unicode 码点（runes）计数；`TextField.maxLength` 在 Flutter 中按 grapheme cluster 计数。极端 emoji ZWJ 序列下客户端可能放行 >2000 码点的文本，`ChatController.send` 会静默返回。属边缘 UX 风险，建议后续统一计数方式。
5. **聊天页被覆盖时的“已读”**：若未来支持在聊天页之上再压入另一个聊天页，上层页面下方的 `ChatController` 仍 attached，可能把不可见会话的新消息标记为已读。当前 UI 没有聊天页叠加聊天的入口，暂不可达；记录为后续风险。
6. **默认 JWT 密钥**：`dev-secret-change-me` 仅适合开发；README/协议已要求生产覆盖。

## 5. 未覆盖项与风险

- 未做 Android / Web 运行时验证（仅确认 Windows debug 构建）。
- 未做 iOS（需 macOS）。
- UI 文本输入相关流程被后台自动化能力阻塞（见 2.3），这些路径由 `flutter test`、后端 smoke/对抗脚本与静态审查覆盖，但缺少真实 GUI 端到端证据。
- 未做 100 用户 / 长时压测、内存增长、慢客户端背压测试；仅覆盖 10 路并发 DM。
- 未运行 `go test -race`（Windows 环境未验证 CGO/race 可用性）。
- 未验证多设备/多客户端同时在线于同一账号的 GUI 行为（后端双连接已覆盖）。
- 未测试服务端进程被强杀后的 WAL 恢复（仅做正常启动/停止）。
- UI 的在线状态绿点未在界面上目视验证（联系人 Tab 无法后台切换）。

## 6. 结论

- 后端：build / vet / test 全绿；39 项 smoke、176 项对抗性检查、9 项限流检查全部通过，未发现鉴权、IDOR、未读、分页、presence、WS 边界上的 P0/P1 问题。
- 客户端：`flutter analyze` 0 issue、59 项测试全绿（含 6 项生命周期回归）、Windows debug 构建成功；真实构建产物在 18791 上完成自动登录、会话列表/未读、实时更新、断线重连与停机期间消息补拉（列表级）、建群页与成员多选、退出登录等可后台验证的 UI 冒烟。
- 发现 2 个 P2：服务端 JSON 尾部宽松解析、客户端重连时相同文本 pending 消息的模糊匹配可能误删；均不阻塞 MVP 发布，建议修复或跟踪。
- 结论：**达到 MVP 可发布标准**（无 P0/P1，核心后端与构建验收通过）；UI 文本输入相关的完整交互因测试环境后台限制未取得 GUI 证据，建议在有前台操作许可的环境补一轮注册/登录/发消息/打开会话的端到端冒烟。

## 7. 证据文件

- `qa/logs/go-test-final.log`
- `qa/logs/smoke-final.log`
- `qa/logs/adversarial-final.log`
- `qa/logs/rate-limit-final.log`
- `qa/logs/flutter-pub-get-3ce6f06.log`
- `qa/logs/flutter-analyze-3ce6f06.log`
- `qa/logs/flutter-test-3ce6f06.log`
- `qa/logs/chat-lifecycle-test.log`
- `qa/logs/flutter-build-3ce6f06.log`
- `qa/logs/ui-setup.log`
- `qa/logs/ui-peer.log`
- `qa/logs/offline-pull.log`
- `qa/logs/restore-bob.log`
- 测试脚本：`qa/scripts/adversarial.mjs`、`rate-limit.mjs`、`ui-setup.mjs`、`ui-peer.mjs`、`send-once.mjs`、`make-bob-token.mjs`
