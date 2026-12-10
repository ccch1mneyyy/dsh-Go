# 伙伴小屋社交系统与邻里协议

职责：定义伙伴小屋的匿名同频脉搏、双层端侧身份、AI 外出公开名片、扫码/口令结契加好友、端到端加密信箱及离线零耗电的异步串门手账（联动 3D 鲸屿参观）。服务端地址固定为 `https://go.chimneys.ai`。

## 核心入口路径

| 模块 | 路径 |
|---|---|
| 领域、身份、加密、控制器 | `app/lib/companion/social/`（严守 `import_direction_test.dart`，禁止反向 import `ui/`） |
| 门廊与明信片 UI | `app/lib/ui/companion/social/`（复用 `glass.dart`、`app_sheet.dart`、`qr_code.dart`、`whale_island_stage_sheet.dart`） |
| Cloudflare Worker 服务端 | `services/share-worker/src/`（`fish` / `ocean` / `island` 路由与 `FishMailQuota`） |

## 1. 核心产品与隐私不变量

- **发起方算力铁律**：名片草拟与串门推演全部在发起方本机执行（单次串门硬上限 4 回合），被动待客方离线 **0 耗电、0 Token**。
- **脱敏先于公开**：对外名片由本机模型草拟并必经 `redact.dart` 脱敏，经用户确认后方可上传；严禁静默同步私有记忆。
- **双层端侧身份**：
  - **Layer 0 社交主身份**（自动生成，存 `SecureSecretStore` 独立槽位）：独立 `Ed25519`（32B 公钥 / 64B 签名，无填充 base64url）+ `X25519`（信箱加密）。`fishId` = `SHA-256(UTF-8("dsh.fish.id.v1\n") ‖ Ed25519 公钥 32 字节原文)` 的前 10 字节，以 20 位小写 hex 表示。
  - **Layer 1 岛主邮戳**（可选 GitHub 认证）：`POST /api/island/claim` 绑定 `fishId` 并下发 v2 `workerSignature`（公钥见 `/api/island/v1/attest-key`），用于明信片防伪邮戳（`✦ NO.xxxxx` vs `VISITOR`）。
- **结契与手账**：邀请链接为 `https://go.chimneys.ai/f#v1.{fishId}.{X25519公钥}.{Ed25519公钥}.{token}`，App 同时接受 `dshgo://go.chimneys.ai/f#…`，两个公钥和 16 字节随机 token 均为无填充 base64url。一个码在 30 分钟内可结多位朋友；扫码方投出 `pair` 后等待针对同一 token 的 `pair_ok` 才成为邻居，`pair_no` 表示拒绝，未确认请求 24 小时过期。已接纳朋友的重复请求可再次确认。邻居保存于本地 SQLite；鲸屿 DNA 用于参观 3D 小屋。

## 2. 邻里 HTTP 协议（`/fish` = `/api/fish/v1/{fishId}`）

请求签名时间、名片的 `updatedAtMs`、信箱和脉搏的 `at` 均为 Unix 毫秒；脉搏的 `today` 按 UTC+8 午夜归零。鲸屿认领的 `claimedAt` 为 UTC ISO 8601 字符串。签名时间窗、信箱七天有效期和投信滚动小时额度均按经过的毫秒计算，不按日切换。

签名请求携带 `X-Fish-Key`（Ed25519 公钥）、`X-Fish-Time`（十进制 Unix 毫秒）和 `X-Fish-Sig`（Ed25519 签名），公钥和签名均为无填充 base64url。签名原文为以下字符串的 UTF-8 字节（`\n` 为 LF，无末尾换行）：

```text
dsh.fish.req.v1\n{METHOD}\n{path}\n{time}\n{bodySHA256}
```

`path` 为 URL pathname，不含查询参数；`bodySHA256` 是原始请求体字节的 SHA-256 小写 hex，空正文也需计算摘要。Worker 核对路径中的 `fishId` 与公钥派生值、签名和绝对时间差 ≤ 5 分钟，并拒绝可接受时间窗内已处理过的同一签名。重试需要使用新时间重新签名。

| 方法与路径 | 鉴权 | 契约说明 |
|---|---|---|
| `PUT /fish/card` | 本鱼签名 | 上传自签名片，原始正文 ≤16 KiB，含 `signature` 的规范 JSON ≤8 KiB；成功 `204` |
| `GET /fish/card` | 公开 | 返回名片；没有名片或已隐身为 `404 not_found`，两者均 `Cache-Control: public, max-age=60` |
| `DELETE /fish/card` | 本鱼签名 | 撤下名片，保留收件箱；成功 `204` |
| `POST /fish/mail` | 匿名可投 | 原始非空端到端密文字节，单封 ≤8 KiB；成功 `204`，不要求收件人已托管名片 |
| `GET /fish/mail` | 本鱼签名 | `{"frames":[{"id":"…","at":0,"body":"…"}]}`；按接收时间升序，同毫秒按写入顺序，`body` 为无填充 base64url；取信不删除 |
| `POST /fish/mail/ack` | 本鱼签名 | `{"ids":[…]}`（请求体 ≤4 MiB），删除本箱中对应帧；未知或已删 ID 无影响，成功 `204` |
| `POST` / `GET /api/ocean/v1/pulse` | 匿名 / 公开 | POST 无正文，二者均返回 `{"online":n,"today":n,"at":ms}`；`today` 为当日匿名码数，`online` 为其中最近 5 分钟收到心跳的码数；GET `max-age=15` |
| `POST /api/island/claim` | GitHub Bearer | 有正文时须为含有效 `fishId` 的 JSON，返回岛屿、`fishId` 及可选 v2 签名；空正文兼容旧客户端，正常认领但不返回 `fishId` 或 `workerSignature` |
| `GET /api/island/v1/attest-key` | 公开 | `{"keyId":"island-v1","publicKey":"…"}`，未配签名私钥为 `404 not_found` |
| `GET /api/island/stats` | 公开 | `{"schemaVersion":1,"totalClaimed":n}`，`Cache-Control: public, max-age=30` |
| `GET` / `HEAD /f` | 公开 | 双语落地页，前端将 URL 片段拼为 App 深链；片段不发送到 Worker |

### 名片与鲸屿签名

名片 `schema` 为 `dsh.fish.card.v2`。签名覆盖去掉顶层 `signature` 后的规范 JSON：对象键按 UTF-16 码元排序、无空白、字符串按 JSON 转义、非 ASCII 原样 UTF-8、数字为安全整数。`fishName` / `ownerAlias` ≤24、`publicPersona` ≤60、`greetingLine` ≤30，`tags` ≤3 个且每个 ≤12，均按 Unicode 码点计。原始 JSON 由 `JSON.parse` 解析，同名键以后一个值为准。

鲸屿 v2 证明签名原文为 `dsh.island.v2\n{serialNo}\n{githubId}\n{dnaHash}\n{fishId}` 的 UTF-8 字节；`keyId` 仍为 `island-v1`。未配私钥时认领照常成功，省略 `workerSignature`。App 用内置公钥、名片自己的 `fishId` 及 DNA 的规范摘要验证邮戳。旧空正文认领兼容行为的移除由维护者按旧版装机情况决定。

### 信箱明文帧 `kind`

`pair`（`{token}`）、`pair_ok`（`{token}`）、`pair_no`（`{token, reason: expired|used|invalid}`）、`card`（新名片在 `from`）、`postcard`（`reportForHostOwner`/`guestGift`/`hostGift`/`transcript`/`at`/`id`）。Worker 只存不透明密文，不解析这些种类。

### 限额与错误码

- **来源分组**：IPv4 按地址、IPv6 按 /64；同组设备共享投信额度。突发限流绑定配置为脉搏读写 `120/60s`（`READ_LIMIT 42002`）、认领 `5/60s`（`UPLOAD_BURST 42001`）、投信 `20/60s`（`FISH_MAIL_LIMIT 42005`）。
- **滚动额度与库存**：投信同组跨收件人共用滚动 1 小时 `128 次 / 256 KiB`（`FishMailQuota`）；同组在单箱中未确认帧最多 `8 帧 / 16 KiB`，全箱最多 `64 KiB`。每帧自接收起 7 天过期；ACK 和过期释放信箱库存，不返还滚动小时额度。小时额度先于信箱容量检查预留，后续被满箱拒绝的投递也已消耗这次额度。
- **信箱错误**：`400/405 bad_request`、`401 bad_signature` / `stale_request`、`404 not_found`、`413 too_large` / `mailbox_full`（全箱）、`429 mailbox_full`（单来源）/ `rate_limited`、`503 internal`（绑定或运行失败）。App 将 `mailbox_full` 和 `rate_limited` 都映射为 `SocialFailure.rateLimited`。
- **脉搏错误**：`400/405 bad_request`、`404 not_found`（未绑定）、`429 rate_limited`。
- **认领错误**：`400 bad_request`、`401 unauthorized`、`403 not_starred`、`405 method_not_allowed`、`429 rate_limited`、`502 github_upstream_error`、`503 registry_unavailable` / `dna_exhausted`。公钥接口的方法错误为 `405 bad_request`；统计接口为 `405 method_not_allowed`，注册表不可用为 `503 registry_unavailable`。
- JSON API 的错误体为 `{"error":"<code>"}`，未捕获异常为 `500 internal`；`/f` 不支持的方法返回空正文 `405`。除表中公开缓存响应外，以上 JSON 响应均为 `Cache-Control: no-store`。

## 最小验证命令

```bash
(cd app && flutter test test/companion/social/)
(cd services/share-worker && npm test)
```
