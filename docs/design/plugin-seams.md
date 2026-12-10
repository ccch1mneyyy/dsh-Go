# 插件接缝、网页岛与插件市场

职责：定义第三方网页插件接入原生 UI 的座位规划（原生适配器优先、网页岛兜底）、声明式界面自定义（`ui.json`）及插件市场索引与风险标记契约。原生插件传输协议与视图格式另见 [native-plugins-protocol.md](native-plugins-protocol.md)、[native-plugins-views.md](native-plugins-views.md)；插件配置页见 [plugin-config.md](plugin-config.md)。

## 核心入口路径

| 模块 | 路径 |
|---|---|
| 座位规划与 slot 目录 | `app/lib/plugins/seams/`（`seams.dart`, `seat_planner.dart`, `slot_catalog.dart`, `seat_state.dart`） |
| 网页岛与预算控制 | `app/lib/ui/plugins/islands/`、`app/lib/ui/plugins/seats/`、`app/assets/islands/island.{js,css}` |
| 原生插件宿主与视图 | `app/lib/plugins/native/`、`app/lib/ui/plugins/native/`、`app/lib/ui/chat/dsh_ui/` |
| 声明式自定义 `ui.json` | `app/lib/ui_config/` |
| 插件市场客户端与 Worker | `app/lib/state/plugins/plugin_market.dart`、`app/lib/ui/plugins/market_tab.dart`、`services/share-worker/src/market.ts` |
| Bridge 与路由守卫 | `runtime/bridge/dsh-go-bridge/lib/client.js`、`packages/dsh_client/lib/src/client_inventory_api.dart`、`runtime/patches/route-guard.diff` |

## 1. 三条集成路径与座位规划

1. **零 App 代码原生**：命令、技能、Config schema、工具、`dsh-ui` 围栏（含 `@changfenhuang/dsh-genui` 方言识别）与 `presentationMeta` 自动渲染在斜杠菜单、设置表单与工具卡中。
2. **原生插件协议（`dshGo`）**：插件在 `package.json` 声明贡献，App 用声明式原生组件渲染（胶囊、消息菜单、状态条、对话详情/全部功能面板、工具卡、声音/字幕/文件能力），跨本机/SSH/Relay 均可用。
3. **网页 slot 接缝**：`seat_planner.dart` 按序回落——**原生适配器 → 网页岛（WebView 加载官方网页版，经 `<div data-slot="KEY">` 仅露出目标 slot）→ 「在网页版打开」→ 隐藏**。
   - **岛预算不变量**：单岛即一套完整官方 Web 客户端（~百 MB 级），严禁“每条消息一个岛”；仅支持整页、面板、浮层三种形态，同屏最多 1–2 个。
   - **多 slot 归位**：对话级视图（`conversation.view`、`sidebar.right.pane.tab` 等）收口到对话详情「插件」页签；聊天页 7 个输入/消息附加 slot 汇总至聊天页「插件」弹层；替换类高风险 slot（`replaceRisk: shadows-shipped-ui`）不覆写原生核心页面，未接线 slot 在插件详情如实提示「在网页版打开」。
   - **安全前置**：启用网页岛前，本机引擎必须开启 `route-guard.diff` 路由守卫，阻断本机其他 App 无鉴权调用 webserver 插件路由；Relay 中转主机无 HTTP 通道，不启网页岛。
   - **审美边界**：插件只提供意图（结构、语义色调、`accent: "app"` 与白名单图标名），几何尺寸、边距与动效归 App 统一控制。

## 2. 声明式自定义（`$DSH_HOME/dsh-go/ui.json`）

- 只允许声明（显隐、排序、快捷项等），**不可执行任意代码**；配合内置技能 `dsh-go-ui` 供用户通过自然语言微调原生界面。

## 3. 插件市场（索引、分区与风险标记）

- **索引地址**：官方市场 format-1 索引位于 `https://go.chimneys.ai/market/index.json`（Worker Cron 每 10 分钟同步至公开桶 `dl.chimneys.ai/market/`，经 zone Redirect Rule 跳转）。
- **三个分区**：`官方`（`tier: official`，如 `@ccch1mneyyy/dsh-media`，不预装进运行时，按需一键安装）、`适配 DSH Go`（`tier: community`，通过原生协议检查）、`全部`（dshfind format-1 全量索引）。
- **自动上架与风控**：通过 GitHub 提交与自动校验后合并上架，自动检查产生的风险标志（`flag`）在卡片与详情中显式标给用户。鸿蒙本机拒绝 pnpm 安装/更新/卸载（见 `docs/design/harmonyos/runtime-architecture.md`）。

## 最小验证命令

```bash
(cd app && flutter test test/plugins/ test/chat/dsh_ui/)
(cd packages/dsh_client && dart test test/dsh_go_api_test.dart test/dsh_go_capabilities_test.dart)
node --test runtime/tests/native-*.test.mjs
```
