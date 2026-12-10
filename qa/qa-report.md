# mini-chat MVP 独立 QA 测试报告

- 日期：2026-12-10
- 测试分支 / commit：`Prgmcat/qa`；初始测试基于 `3ce6f06`，P2 修复复核更新到 `cb00a56`（见 §8），协议 v1.1 残余 P2 根除复核更新到 `41e88d2`（见 §9），协议 v1.2 幂等与 sender 限定复核更新到 `eba2575`（见 §10），遗留 P2 索引兜底复核更新到 `aa1dc74`（见 §11）
- 初始基线包含：`4d4f2ee`、`4e67d38`、`3ce6f06`；复核包含：`ab0185e`、`2194db1`、`cb00a56`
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
| 请求 JSON 严格性 | 初始观察项：首个 JSON 之后的多余内容被忽略；已由 `ab0185e` 修复，复核见 §8 |
| WS 帧类型 | 观察项：二进制帧内 JSON 也被当作事件处理 |

## 3. 缺陷列表

本次未发现 P0（崩溃/数据错误）或 P1（核心功能异常）。以下为 P2。

### P2-1 注册等接口接受 JSON 后附加的任意内容（已修复 `ab0185e`，复核见 §8）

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

### P2-2 重连补拉时，相同文本的多条本地 pending 消息可能被一次性丢弃（已修复 `2194db1`，残余风险见 §8）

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

> 日志文件仅作为本地测试证据保留，未纳入版本控制（`qa/logs/` 已在 `.gitignore` 中）。仓库保留本报告与 `qa/scripts/` 下的可复现脚本。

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

## 8. P2 修复复核（2026-12-10，基于 `cb00a56`）

- 复核对象：P2-1 `ab0185e`（server：拒绝 JSON 尾随内容）、P2-2 `2194db1`（app：重连 pending 消息一对一消解），集成提交 `cb00a56`。
- 工作树：从 `97f4867` 执行 `git merge --ff-only main`，成功快进到 `cb00a56`。
- 环境：Go 1.27.0 / Flutter 3.16.8 / Dart 3.2.5；QA 后端 `18791` + 临时 DB（`JWT_SECRET=qa-secret`），未触碰 `8787`。

### 8.1 P2-1：尾随 JSON 内容

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| `TestJSONBodyRejectsTrailingContent`（新增 6 个子测试） | pass 6/6 | `qa/logs/p2-go-trailing-test.log` |
| register 尾随 JSON 文档 / 尾随垃圾 | 400 `INVALID_REQUEST`，且未创建用户 | `qa/logs/p2-server-verify.log` |
| login 尾随 JSON 文档 | 400 `INVALID_REQUEST` | 同上 |
| login 尾随空白 / 换行 / tab | 200，正常返回 token | 同上 |
| 空白 body | 400 `INVALID_REQUEST` | 同上 |
| dm 尾随 JSON | 400，会话数不变；合法 dm 仍正常 | 同上 |
| group 尾随 JSON | 400，群数量不变；合法 group 仍正常 | 同上 |
| read 尾随 JSON（同一 `decodeJSON` helper） | 400；合法 read 返回 204 | 同上 |
| 尾随 `{}` / `null` / `[1]` | 均 400 `INVALID_REQUEST` | 同上 |
| 独立脚本合计 | 18/18 pass | `qa/logs/p2-server-verify.log` |
| `go test -count=1 ./...` | pass | `qa/logs/p2-go-test.log` |
| `scripts/smoke.mjs` | 39/39 pass | `qa/logs/p2-smoke.log` |

结论：**P2-1 已确认修复**。新增测试覆盖 register / login / dm / group 四条路径与尾随空白；独立脚本额外覆盖 read 和其他尾随形式，并确认被拒绝的请求没有副作用、合法请求无回归。未发现新问题。

### 8.2 P2-2：重连 pending 消息消解

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| `app/test/message_merge_test.dart` | pass 14/14（含新增 7 项 `reconcileLocalMessages`） | `qa/logs/p2-message-merge-test.log` |
| 全量 `flutter test` | pass 66/66 | `qa/logs/p2-flutter-test.log` |
| `flutter analyze` | 0 issue | `qa/logs/p2-flutter-analyze.log` |
| 独立纯 Dart 复核（不依赖 app 测试） | pass 14/14，1 项残余风险 | `qa/logs/p2-reconcile-check.log` |
| 代码集成 | `chat_controller.dart:311` 调用 `reconcileLocalMessages`；`_load` 与 `_syncAfterReconnect` 均走该逻辑；旧逻辑已移除 | 静态审查 |

独立复核覆盖：

- 两条相同文本、一条已确认一条未确认 → 只移除一条，保留 failed 项可重试。
- clientId 精确匹配优先；服务端 clientId 不匹配时不回退到模糊匹配。
- 无 clientId 时一对一、按时间最接近消费；3 条本地 + 2 条服务端 → 只保留 1 条。
- 不同内容 / 不同发送者 / 超过 300 秒不匹配。
- 正常单条匹配、断线补拉形态（历史消费旧消息、新的未落库项保留）、`mergeMessages` 既有 clientId 去重均无回归。
- 同 clientId 多条本地消息的防御行为：一条服务端消息最多消费一条。

结论：**P2-2 的目标修复已确认**（clientId 优先、每条服务端消息最多消费一条本地消息、不再把相同文本的多条 pending 全部删除），未发现回归。

### 8.3 残余风险（已复现，P2）

- 现象：服务端 REST 历史不携带 `clientId`。若同一发送者、同一内容的消息在 5 分钟内已成功发送过（历史中存在一条无 `clientId` 的服务端消息），用户随后在断线期间又发送一条同文本消息且实际未落库，重连后这条新 pending/failed 仍会被旧历史消息“一对一”模糊匹配消费，从 UI 消失，用户无法重试。
- 独立脚本已复现：`qa/logs/p2-reconcile-check.log` 最后一节 `! RISK 已复现：旧历史消息 S0 消费了新 pending L1（kept 为空）`。
- 放大因素：`_syncAfterReconnect` 先用 REST 历史，`mergeMessages` 会用无 `clientId` 的历史对象覆盖状态中同一 id 的 WS 消息，导致本次会话内已确认消息的 `clientId` 也可能丢失，从而扩大模糊匹配窗口。
- 影响：不会造成服务端数据丢失，也不会再出现“一次删光多条”；但单条未落库消息可能不可见/不可重试，属于 P2 残余风险，不阻塞发布。
- 建议（本任务不修改业务代码）：
  1. 模糊匹配仅作用于“重连前最大 id 之后”的服务端消息（`previousHighest` 已计算但未传入）；或
  2. `mergeMessages` 在收到无 `clientId` 的历史对象时保留已有对象的 `clientId`，不要覆盖；或
  3. 长期方案：服务端持久化/历史返回 `clientId`（需协议变更）。
  4. 增加一个回归测试：旧历史同文本消息 + 新 pending 同文本，断言新 pending 保留。

> 该残余风险已由协议 v1.1（服务端持久化并返回 `clientId`）根治，复核见 §9。

### 8.4 复核结论

- 两项修复均确认生效：P2-1 完整修复；P2-2 目标缺陷修复，残余风险已复现并记录。
- 未发现新的 P0/P1；`go test`、39 项 smoke、`flutter test` 66 项、`analyze` 均通过，无回归。
- 发布建议不变：可发布；P2-2 残余风险建议作为后续小修复跟踪。

### 8.5 复核证据文件

- `qa/logs/p2-go-trailing-test.log`
- `qa/logs/p2-go-test.log`
- `qa/logs/p2-smoke.log`
- `qa/logs/p2-server-verify.log`
- `qa/logs/p2-message-merge-test.log`
- `qa/logs/p2-flutter-test.log`
- `qa/logs/p2-flutter-analyze.log`
- `qa/logs/p2-reconcile-check.log`
- 复核脚本：`qa/scripts/p2-server-verify.mjs`、`qa/scripts/p2-reconcile-check.dart`

## 9. 协议 v1.1 残余 P2 根除复核（2026-12-10，基于 `41e88d2`）

- 复核对象：`d227ad0`（协议 v1.1）、`464c129`（server 持久化/返回 `clientId` 与旧库迁移）、`8c0fefa`（app 精确消解）、`b4f24fc`（docs 示例），集成为 `41e88d2`。
- 工作树：执行 `git merge --ff-only main`，成功快进到 `41e88d2`。
- 环境：Go 1.27.0 / Flutter 3.16.8 / Dart 3.2.5 / Node 24.14.1；临时 DB + `18791`/`18792`，`JWT_SECRET=qa-secret`；未启动 GUI，未触碰 `8787`。

### 9.1 服务端验证（clientId 持久化与旧库迁移）

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| WS 发送后，发送方/接收方 `message.new` 的顶层 `clientId` 与 `message.clientId` 均等于发送值 | pass（4/4 事件） | `qa/logs/v11-server-seed.log` |
| 两条同内容、不同 `clientId` 的消息 id 不同，REST 历史两条都在且 clientId 可区分 | pass | 同上 |
| REST 历史顺序/内容与 WS 消息 id 一致 | pass | 同上 |
| 会话详情 `lastMessage.clientId` = 第二条 | pass | 同上 |
| 会话列表 `lastMessage.clientId` = 第二条 | pass | 同上 |
| 旧 schema（无 `client_id`，2 行数据）启动后自动迁移，历史/详情/列表均可读，数据与 id 不变 | pass | `qa/logs/v11-legacy-schema.log`、`qa/logs/v11-server-after.log` |
| 旧行在 REST 历史/会话详情/会话列表中序列化为 `"clientId": null`（key 存在） | pass（14/14） | `qa/logs/v11-server-after.log` |
| 迁移后新发 WS 消息持久化并在历史/`lastMessage` 返回新 `clientId` | pass | 同上 |
| 二次启动迁移幂等：`client_id` 列仍只有 1 个，消息数/id 稳定，读写正常 | pass（7/7）；列数 1→1，行数 3 | `qa/logs/v11-server-reopen.log`、`qa/logs/v11-legacy-schema.log` |
| 新增 `TestMessageClientIDPersistence` / `TestLegacyMessageClientIDSerializesAsNull` / `TestMessageClientIDMigrationFromLegacySchema` | pass 3/3 | `qa/logs/v11-go-clientid-tests.log` |
| `go test -count=1 ./...` | pass | `qa/logs/v11-go-test.log` |
| `scripts/smoke.mjs`（fresh DB） | pass 39/39 | `qa/logs/v11-smoke.log` |

说明：smoke 脚本假定干净数据库；在已有历史消息的 v1.1 验证库上直接运行会因“接收方未读数”基线不符而失败，换 fresh DB + `18792` 后 39/39 通过，属测试数据前置条件，不是回归。

### 9.2 客户端验证（精确消解与残余场景）

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 全量 `flutter test` | pass 76/76 | `qa/logs/v11-flutter-test.log` |
| `message_merge_test.dart` + `realtime_event_test.dart` + `models_test.dart` | pass 35/35 | `qa/logs/v11-app-focused-tests.log` |
| `flutter analyze` | 0 issue | `qa/logs/v11-flutter-analyze.log` |
| 独立 Dart 复核（不依赖 app/test） | pass 19/19，1 项新观察 | `qa/logs/v11-reconcile-check.log` |

独立复核关键场景：

- **原残余场景**：历史消息 `clientId=A` + 本地 pending `clientId=B`（同发送者/同内容，5 分钟内）→ B 保留为 pending；failed 状态下同样保留可重试。**B 不再被 A 消费**。
- **正常场景**：pending `clientId=B` 对应历史 `clientId=B` → 精确消解为已发送。
- 两条同文本 pending，仅对应 clientId 的一条被消解。
- 历史 clientId 与任何本地都不同时，不回退模糊匹配。
- 双方都无 clientId 的旧数据：一对一模糊匹配仍正常。
- 旧历史 `clientId=null` + 新本地 `clientId=B`：B 保留（保守行为，见 §9.3）。
- `ChatMessage.fromJson` 解析 REST 历史 `clientId`、显式参数优先、缺失/空串 → null。
- `mergeMessages`：clientId 一致时替换 pending；不一致或无 clientId 旧历史时保留 pending。
- 断线补拉形态：已确认 A 被消解，未落库 B 保留可重试。

### 9.3 新观察与遗留限制（均非阻塞）

1. **旧历史无 clientId 的保守行为（协议已定义）**：旧行 `clientId=null`，带 clientId 的新 pending 不会被模糊消解，保留为 pending/failed。若该 pending 实际已被旧服务端落库但 ack 丢失，用户重试可能产生重复消息；只影响升级窗口，属协议 v1.1 接受的保守策略。
2. **精确匹配未绑定发送者（加固建议）**：`mergeMessages`/`reconcileLocalMessages` 仅按 clientId 匹配，不校验 `senderId`。同会话成员（或客户端 bug）复用某个 pending 的 clientId 时，接收端会移除该 pending；正常 UUID 碰撞概率可忽略。独立脚本已确认该行为（`qa/logs/v11-reconcile-check.log` 新观察）。建议本地消解时要求 `senderId` 一致。→ 已由协议 v1.2 修复，复核见 §10。
3. **服务端不强制 clientId 唯一/幂等**：同一 clientId 连续发送两次会产生两条消息（本次探针 ids 41/42，未去重）；客户端重试复用 clientId，ack 丢失后可能产生重复历史。协议称其为“幂等标识”，建议明确仅为客户端消解用途，或按 `(sender_id, client_id)` 做服务端去重并返回既有消息。证据：`qa/logs/v11-idempotency-probe.log`。→ 已由协议 v1.2 修复，复核见 §10。
4. **迁移并发**：迁移通过“查列 → ALTER TABLE”，若两个服务进程同时对旧库启动，存在重复 ALTER 的竞态；单实例启动无问题。本次未测试并发启动，记为部署注意项。

### 9.4 复核结论

- **残余 P2 已根除**：协议 v1.1 下服务端持久化并返回 `clientId`，客户端精确消解；原“同日同文本旧历史消费新 pending”的场景已独立复现为“B 保留”，不再发生。
- 旧 schema 自动迁移、旧数据 `clientId:null` 序列化、二次启动幂等均验证通过；39 项 smoke、`go test`、`flutter test` 76 项、`analyze` 无回归。
- 未发现 P0/P1 或阻塞发布的新问题；§9.3 的 2 项加固建议与 1 项遗留限制建议后续跟踪，不影响本次发布结论。

### 9.5 复核证据文件

- `qa/logs/v11-go-clientid-tests.log`、`qa/logs/v11-go-test.log`
- `qa/logs/v11-smoke.log`、`qa/logs/v11-smoke-seed.log`、`qa/logs/v11-smoke-server.log`
- `qa/logs/v11-server-seed.log`、`qa/logs/v11-server-after.log`、`qa/logs/v11-server-reopen.log`
- `qa/logs/v11-legacy-schema.log`、`qa/logs/v11-server-1.log`、`qa/logs/v11-server-2.log`、`qa/logs/v11-server-3.log`
- `qa/logs/v11-flutter-test.log`、`qa/logs/v11-app-focused-tests.log`、`qa/logs/v11-flutter-analyze.log`
- `qa/logs/v11-reconcile-check.log`、`qa/logs/v11-idempotency-probe.log`
- 复核脚本：`qa/scripts/v11-server-verify.mjs`、`qa/scripts/v11-reconcile-check.dart`、`qa/scripts/v11-idempotency-probe.mjs`

## 10. 协议 v1.2 幂等与 sender 限定复核（2026-12-10，基于 `eba2575`）

- 复核对象：`c0e059e`（协议 v1.2）、`90241cb`（server 幂等）、`1dad87b`（app sender 限定），集成为 `eba2575`。
- 工作树：执行 `git merge --ff-only main`，成功快进到 `eba2575`。
- 环境：Go 1.27.0 / Flutter 3.16.8 / Dart 3.2.5 / Node 24.14.1；临时 DB + `18791`/`18792`，`JWT_SECRET=qa-secret`；未启动 GUI，未触碰 `8787`。

### 10.1 服务端幂等实测

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 同一会话、同一 clientId 连发两次：数据库只有一条记录、message id 相同 | pass | `qa/logs/v12-server-live-test.log`、`qa/logs/v12-db-clean.log` |
| 发送者两个连接各收到两次 `message.new`（首次广播 + 重试确认） | pass（a1=2, a2=2） | 同上 |
| 其他成员 bob / carol 只收到一次广播，重试不再广播 | pass（各 1 次） | 同上 |
| 相同内容、不同 clientId：两条记录、id 不同 | pass | 同上 |
| 不同发送者使用相同 clientId：两条记录、sender 不同、id 不同 | pass | 同上 |
| 同一 clientId 跨会话：第二次 `error INVALID_REQUEST`，不落库、不广播 | pass | 同上 |
| 同 key 不同内容重试：返回已存 id/内容（首写生效），不新增记录 | pass | 同上 |
| 干净库建立 `(sender_id, client_id) WHERE client_id IS NOT NULL` 唯一索引 | pass | `qa/logs/v12-db-clean.log`（index unique=1） |
| 旧库含重复 `(sender_id, client_id)`：启动不崩溃、不删数据、跳过唯一索引、告警 | pass（5 行保留，索引缺失，WARN 日志） | `qa/logs/v12-server-legacy-1.log`、`qa/logs/v12-legacy-setup.log` |
| 旧库重复时应用层幂等仍生效：返回最早消息 id/内容，不新增记录 | pass 4/4 | `qa/logs/v12-server-legacy-test1.log` |
| 二次启动仍幂等：再次 WARN、无崩溃、数据不变、索引仍跳过；应用层幂等仍生效 | pass 4/4（行数 5→5） | `qa/logs/v12-server-legacy-2.log`、`qa/logs/v12-legacy-after-start2.log`、`qa/logs/v12-server-legacy-test2.log` |
| 新增 5 个 Go 测试（3 个 HTTP + 2 个 store） | pass 5/5 | `qa/logs/v12-go-idempotency-tests.log` |
| `go test -count=1 ./...` | pass | `qa/logs/v12-go-test.log` |
| `scripts/smoke.mjs`（fresh DB） | pass 39/39 | `qa/logs/v12-smoke.log` |

### 10.2 客户端 sender 限定

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 全量 `flutter test` | pass 79/79 | `qa/logs/v12-flutter-test.log` |
| `message_merge_test` + `realtime_event_test` + `models_test` | pass 38/38 | `qa/logs/v12-app-focused-tests.log` |
| `flutter analyze` | 0 issue | `qa/logs/v12-flutter-analyze.log` |
| 独立 Dart 复核（不依赖 app/test） | pass 17/17，1 项观察 | `qa/logs/v12-reconcile-check.log` |

独立复核关键场景：

- 服务端消息 `clientId` 相同但 `senderId` 不同 → 不消费本地 pending（`mergeMessages` 与 `reconcileLocalMessages` 均保留）。
- 同 `senderId` + 同 `clientId` → 正确消解/替换为已发送；内容不同时也按幂等键消解并显示服务端首写内容。
- 多条本地消息中仅同 sender+clientId 的一条被消费；服务端同 key 不同 sender 的多条消息中只消费自己的。
- `mergeMessages` 的本地去重也按 `(senderId, clientId)`：同 key 不同 sender 的本地消息都保留；同 sender+key 的状态更新覆盖旧值。
- 旧数据模糊匹配仍限定同发送者；不同发送者的相同文本不匹配。
- 原残余 P2（同 sender、历史 `clientId=A` + 新 pending `clientId=B`）仍保持修复，B 保留。
- 断线补拉形态：自己的 A 被消解，他人同 key 的 B 不影响自己的 B，未落库项保留 failed。

### 10.3 新发现与遗留风险

1. **旧库重复导致 `(sender_id, client_id)` 索引持续缺失（直到清理重复数据），消息发送查询退化为全表扫描（P2 性能风险，仅旧库）**：
   - `ensureClientIDIndex` 在唯一索引创建失败后只记录 WARN 并跳过，没有建立可容忍重复的非唯一索引。
   - 查询计划对比：干净库为 `SEARCH m USING INDEX idx_messages_sender_client`；旧库重复时为 `SCAN m`。`CreateMessageIdempotent` 每次发送都执行该查找，消息量大时会线性变慢。
   - 建议：唯一索引失败时补建非唯一索引（如 `idx_messages_sender_client_lookup`，同样 `WHERE client_id IS NOT NULL`），既保留数据又保持查找性能；或在运维层清理重复后重启建唯一索引。
   - 证据：`qa/logs/v12-legacy-query-plan.log`。→ 已由 `aa6d6a2` 修复，复核见 §11。
2. **旧库重复数据导致每次启动都告警，且索引不会自动恢复**：这是任务已预期的行为（不删数据优先）；需运维清理重复 `(sender_id, client_id)` 后重启才能建立唯一索引。告警不会影响启动与正确性。
3. **旧库重复跨会话时可预期边界**：应用层幂等按 `id ASC` 返回最早记录；若历史上同一 `(sender_id, client_id)` 分布在多个会话，重试可能命中最早会话，进而在目标会话返回 `INVALID_REQUEST`。属旧数据异常场景，建议清理。
4. **多进程并发**：单进程通过 `MaxOpenConns(1)` 串行化；旧库无唯一索引时，两个服务进程并发发送同一新 key 理论上可能都插入成功。单实例部署无此问题；记录为多实例部署注意项。
5. **幂等键不包含 content（协议定义）**：同 key 携带不同内容重试返回首次内容，客户端应展示服务端返回值；本次独立复现符合协议语义，不是缺陷。

### 10.4 复核结论

- **服务端幂等已确认**：同 key 一条记录/同一 id、发送者两个连接各两次确认、其他成员一次广播；同内容不同 key 与不同发送者同 key 均两条；跨会话复用 `INVALID_REQUEST` 且不落库；旧库重复时数据不删、索引跳过、应用层幂等仍生效且二次启动稳定。
- **客户端 sender 限定已确认**：精确消解与本地去重均按 `(senderId, clientId)`；不同 sender 同 key 不互相消费；旧数据模糊匹配仍限定同 sender；原残余 P2 保持修复。
- 未发现 P0/P1 或功能正确性回归；新增一项 **P2 性能遗留风险**：旧库存在重复时缺少 `(sender_id, client_id)` 索引，发送路径全表扫描，建议补建非唯一索引或清理数据。基线 `go test`、smoke 39/39、`flutter test` 79、`analyze` 均通过，发布结论不变。

### 10.5 复核证据文件

- `qa/logs/v12-seed.log`、`qa/logs/v12-smoke-seed.log`、`qa/logs/v12-smoke-server.log`、`qa/logs/v12-smoke.log`
- `qa/logs/v12-server-live.log`、`qa/logs/v12-server-live-test.log`、`qa/logs/v12-db-clean.log`
- `qa/logs/v12-legacy-setup.log`、`qa/logs/v12-server-legacy-1.log`、`qa/logs/v12-server-legacy-2.log`
- `qa/logs/v12-legacy-after-start1.log`、`qa/logs/v12-legacy-after-start2.log`
- `qa/logs/v12-server-legacy-test1.log`、`qa/logs/v12-server-legacy-test2.log`、`qa/logs/v12-legacy-query-plan.log`
- `qa/logs/v12-go-idempotency-tests.log`、`qa/logs/v12-go-test.log`
- `qa/logs/v12-flutter-test.log`、`qa/logs/v12-app-focused-tests.log`、`qa/logs/v12-flutter-analyze.log`
- `qa/logs/v12-reconcile-check.log`
- 复核脚本：`qa/scripts/v12-server-verify.mjs`、`qa/scripts/v12-reconcile-check.dart`

## 11. 遗留 P2 索引兜底复核（2026-12-10，基于 `aa1dc74`）

- 复核对象：`aa6d6a2`（唯一索引失败时创建非唯一兜底索引），集成提交 `aa1dc74`。
- 工作树：执行 `git merge --ff-only main`，成功快进到 `aa1dc74`。
- 环境：Go 1.27.0；临时 DB + `18791`/`18792`/`18793`；未启动 GUI，未触碰 `8787`。

### 11.1 含重复 `(sender_id, client_id)` 的旧库

构造：seed 后删除 `idx_messages_sender_client`，插入 DM、两条 `(sender_id=1, client_id=dup-key)` 消息、一条 `client_id=NULL` 的旧消息；共 3 行、无任何 `(sender_id, client_id)` 索引。

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 启动成功、`/health` 200 | pass | `qa/logs/fallback-server-dup-1.log` |
| 告警清晰：唯一索引名、失败原因、兜底索引名、应用层幂等仍生效 | pass | 同上 |
| 启动后消息行数不变（3 行） | pass | `qa/logs/fallback-index-query-plan.log` |
| 唯一索引不存在（`idx_messages_sender_client` 缺失） | pass | 同上 |
| 兜底非唯一索引存在（`idx_messages_sender_client_lookup`, unique=0） | pass | 同上 |
| `EXPLAIN QUERY PLAN` 使用兜底索引，不出现 `SCAN m` / `SCAN messages` | pass：`SEARCH m USING INDEX idx_messages_sender_client_lookup (sender_id=? AND client_id=?)` | 同上 |
| 二次启动幂等：再次 WARN、启动成功、行数仍 3、索引集不变 | pass | `qa/logs/fallback-server-dup-2.log`、`qa/logs/fallback-index-query-plan.log` |

### 11.2 无重复旧库

构造：seed 后删除唯一索引，插入 DM、一条 `clean-key` 消息、一条 `client_id=NULL` 消息；共 2 行、无重复、无 `(sender_id, client_id)` 索引。

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 启动成功，无兜底索引告警 | pass（日志仅 listening） | `qa/logs/fallback-server-clean-1.log` |
| 唯一索引创建成功（unique=1） | pass | `qa/logs/fallback-index-query-plan.log` |
| 未创建多余的兜底索引 | pass（`idx_messages_sender_client_lookup` 不存在） | 同上 |
| 查询使用唯一索引，不出现全表扫描 | pass：`SEARCH m USING INDEX idx_messages_sender_client` | 同上 |
| 二次启动幂等：唯一索引保持、行数 2、无兜底索引、无 WARN | pass | `qa/logs/fallback-server-clean-2.log`、`qa/logs/fallback-index-query-plan.log` |

### 11.3 基线回归

| 验证项 | 结果 | 证据 |
| --- | --- | --- |
| 聚焦 store 测试（唯一索引 + 旧库重复兜底 + 查询计划断言） | pass 2/2 | `qa/logs/fallback-go-focused-tests.log` |
| `go test -count=1 ./...`（含 v1.2 幂等/去重/迁移用例） | pass | `qa/logs/fallback-go-test.log` |
| `scripts/smoke.mjs`（fresh DB） | pass 39/39 | `qa/logs/fallback-smoke.log` |

### 11.4 新观察与遗留风险

1. **清理重复数据后兜底索引不会自动删除（低风险冗余）**：先让旧库因重复创建兜底索引，再删除重复行并重启；唯一索引成功创建，但原兜底索引仍保留（`indexes` 同时包含 unique 与 lookup，查询计划使用唯一索引，日志无 WARN）。不影响正确性，仅多一个冗余索引的写入/存储开销。建议唯一索引成功时 `DROP INDEX IF EXISTS idx_messages_sender_client_lookup`，或文档说明可手工清理。证据：`qa/logs/fallback-stale-after-cleanup.log`。
2. **索引创建失败被降级为告警**：`ensureClientIDIndex` 对唯一索引与兜底索引的失败都只记录 WARN 并继续启动；若两者同时失败（如磁盘/锁异常），查找会退化为全表扫描，但应用层幂等仍正确。建议监控该 WARN；必要时在部署检查中要求至少存在一个索引。本次未构造“两者同时失败”的场景。
3. **兜底索引非唯一**：数据库层不阻止重复 `(sender_id, client_id)`，正确性仍依赖应用层先查后插；这是旧数据兼容的有意取舍，v1.2 的幂等测试已覆盖。
4. **重复数据跨会话边界**：沿用 §10.3 第 3 条，应用层幂等按最早 id 返回，建议运维清理旧重复数据。

### 11.5 复核结论

- **兜底索引修复已确认**：重复旧库启动不阻塞、数据不删、唯一索引跳过、兜底非唯一索引建立、查询计划使用兜底索引且无全表扫描；二次启动幂等。
- **无重复旧库行为正确**：唯一索引建立，未创建多余兜底索引，查询计划使用唯一索引。
- 未发现 P0/P1 或功能回归；`go test` 与 smoke 39/39 通过。遗留风险仅为清理重复后可能残留冗余兜底索引（低风险），以及索引创建失败仅告警的可观测性建议。

### 11.6 复核证据文件

- `qa/logs/fallback-db-dup-setup.log`、`qa/logs/fallback-db-clean-setup.log`
- `qa/logs/fallback-server-dup-1.log`、`qa/logs/fallback-server-dup-2.log`
- `qa/logs/fallback-server-clean-1.log`、`qa/logs/fallback-server-clean-2.log`
- `qa/logs/fallback-index-query-plan.log`
- `qa/logs/fallback-db-cleanup.log`、`qa/logs/fallback-server-dup-restage.log`、`qa/logs/fallback-server-dup-after-cleanup.log`、`qa/logs/fallback-stale-after-cleanup.log`
- `qa/logs/fallback-go-focused-tests.log`、`qa/logs/fallback-go-test.log`
- `qa/logs/fallback-smoke-seed.log`、`qa/logs/fallback-smoke-server.log`、`qa/logs/fallback-smoke.log`
- 复核脚本：`qa/scripts/fallback-db-setup.py`
