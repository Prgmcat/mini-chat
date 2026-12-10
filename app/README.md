# mini-chat Flutter 客户端

Flutter 实现的 mini-chat 多端客户端（Windows / Android / Web），中文界面、Material 3、浅色主题。

- 通信契约：[`../docs/protocol.md`](../docs/protocol.md)
- 产品范围：[`../docs/PRD.md`](../docs/PRD.md)
- 环境：Flutter 3.16.8 / Dart 3.2.5（请勿升级 Flutter）

## 依赖与状态管理

| 用途 | 依赖 |
| --- | --- |
| 状态管理 | `flutter_riverpod` |
| 路由 | `go_router` |
| HTTP | `dio` |
| WebSocket | `web_socket_channel` |
| 凭据存储 | `flutter_secure_storage` |
| 其他 | `uuid`、`intl`、`flutter_localizations` |

## API 地址

默认连接 `http://127.0.0.1:8787`，WebSocket 自动由 `http -> ws`、`https -> wss` 推导。
可以通过 `--dart-define=API_BASE=...` 覆盖：

```sh
flutter run -d windows --dart-define=API_BASE=http://127.0.0.1:8787
```

Android 模拟器访问宿主机请使用 `10.0.2.2`（构建内已开启明文 HTTP）：

```sh
flutter run -d <android-emulator-id> --dart-define=API_BASE=http://10.0.2.2:8787
```

Web（Chrome）：

```sh
flutter run -d chrome --dart-define=API_BASE=http://127.0.0.1:8787
```

> Web 端 `flutter_secure_storage` 依赖浏览器安全上下文，请通过 `localhost` 或 HTTPS 访问。

## 构建

```sh
flutter pub get
flutter analyze
flutter test
flutter build windows --debug
```

## 目录结构

```text
lib/
├─ core/                 # 配置、API/WS 客户端、模型、校验、时间格式化
├─ features/
│  ├─ auth/              # 登录 / 注册
│  ├─ session/           # 登录态、token、WS 服务 Provider
│  ├─ home/              # 底部导航主界面
│  ├─ chat/              # 会话列表、聊天页、消息合并
│  ├─ contacts/          # 联系人
│  ├─ group/             # 新建群聊
│  └─ presence/          # 在线状态
├─ widgets/              # 通用组件
├─ router.dart           # go_router 与登录重定向
└─ main.dart
```

## 测试

`flutter test` 覆盖模型 JSON 解析、消息去重/排序、未读计数、表单校验与时间格式化。
