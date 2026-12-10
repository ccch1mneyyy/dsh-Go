# 伙伴小屋邻里协议

App 连接 `https://go.chimneys.ai`。名片是公开数据，信箱存放加密帧，在线人数使用按日更换的匿名设备码。新增接口的数字时间字段使用 Unix 毫秒，认领沿用原有的 ISO 8601 claimedAt 字符串，日期以 UTC+8 为界。

## HTTP 接口

下表用 `/fish` 代表 `/api/fish/v1/{fishId}`。/fish 下的 PUT、DELETE 和 POST 成功时返回 204 空响应。

| 方法与路径 | 身份 | 请求与成功回包 |
| --- | --- | --- |
| PUT /fish/card | 本鱼签名 | 上传整张自签名片 |
| GET /fish/card | 公开 | 200 名片，或 404 `not_found`。两种响应都带 `public, max-age=60` |
| DELETE /fish/card | 本鱼签名 | 空正文。撤下名片，收件箱继续存在 |
| POST /fish/mail | 匿名可投 | 正文为原始非空密文字节，每封至多 8 KiB |
| GET /fish/mail | 本鱼签名 | `{"frames":[{"id":"…","at":1796630400000,"body":"…"}]}`。请求体为空。按收到时间升序；同毫秒按写入顺序，body 为无填充 base64url |
| POST /fish/mail/ack | 本鱼签名 | `{"ids":["…"]}`。ACK 请求体至多 4 MiB。删除列出的帧，已经删除的 ID 可用新签名再次确认 |
| POST /api/ocean/v1/pulse | 匿名 | 空正文。返回 `{"online":n,"today":n,"at":ms}` |
| GET /api/ocean/v1/pulse | 公开 | 同样的计数，`public, max-age=15` |
| POST /api/island/claim | GitHub Bearer | 非空 JSON 正文含 20 位小写十六进制 `fishId`，返回相同 fishId，配置密钥时加入绑定该身份的 v2 `workerSignature`。旧版空正文仍认证认领，返回不含 fishId 和 workerSignature |
| GET /api/island/v1/attest-key | 公开 | `{"keyId":"island-v1","publicKey":"…"}`，未配置时 404 |
| GET、HEAD /f | 公开 | 双语落地页，浏览器用 URL 片段拼接 App 链接 |

### 身份、请求与名片

每份身份有独立的 Ed25519 签名密钥和 X25519 加密密钥。公钥用 32 字节原文，签名用 64 字节原文；两者的文本编码都是无填充 base64url。对 UTF-8 的 `dsh.fish.id.v1` 加一个 LF，再拼 Ed25519 公钥原始字节，取 SHA-256 的前 10 字节转小写 hex，就是 20 字符的 fishId。

签名请求携带 `X-Fish-Key`、`X-Fish-Time`、`X-Fish-Sig`。用 LF 连接下列五行，不加末尾换行，再对其 UTF-8 字节做 Ed25519 签名。

```text
dsh.fish.req.v1
{大写 HTTP 方法}
{URL pathname}
{X-Fish-Time 的十进制原文}
{实际 HTTP 请求体字节的 SHA-256，小写 hex}
```

空请求体也要散列。签名的路径包含 `/api/fish/v1/{fishId}/…`，查询串不在签名内。入口和收件对象均检查与当前时间的差不超过 300,000 ms；两端点均可用。每个已执行的签名只生效一次，未来时间戳也受保护到其有效窗结束。同一方法、路径和正文若在同一毫秒重复签名，签名字节相同。重试时重新取时间戳，避免把第二次请求识别为重放。

名片 schema 为 `dsh.fish.card.v2`。完整字段示例在 `services/share-worker/test/fixtures/fish-card/valid.json`。自签名只移除最外层 `signature`；排序和序列化覆盖余下所有字段，包括嵌套的证明。对象键按 UTF-16 码元排序，数组保序，字符串按 JSON 转义，不归一化 Unicode，不加空白。跨语言输入使用双方都能精确表示的整数，夹具给出上下界。签名覆盖规范 JSON 的 UTF-8 字节。请求头的签名则始终散列实际发送的正文。

完整名片连同最外层 `signature` 一起规范编码成 UTF-8 后，最多为 8,192 字节。8,192 字节可存，8,193 字节返回 413 `too_large`。PUT 的原始正文最多 16,384 字节。缩进、空白和等价的 JSON 转义都计入这个上限，16,385 字节起返回 413 `too_large`。请求签名取发送原始字节的摘要，名片自签名按上一段计算。无法规范编码的输入（含嵌套过深）返回 400 `bad_request`。客户端应给每个对象使用唯一的字段名，以十进制整数书写数值。按 Unicode 码点计算，fishName、ownerAlias 各至多 24，publicPersona 至多 60，greetingLine 至多 30；tags 至多 3 项，每项至多 12。updatedAtMs 参与签名。whaleIsland 可省略或为 null。存在时需要 serialNo、githubId、handle、dna、dnaHash、workerSignature。Worker 验证名片自签与 fishId。App 独立检查岛屿证明和 DNA 的 canonicalSpec。岛屿证明采用 v2，覆盖以下五行的 UTF-8，无结尾换行。

```text
dsh.island.v2
{serialNo}
{githubId}
{dnaHash}
{fishId}
```

App 用发行时固定的公钥，以及承载此证明的名片自己的 fishId 验证。其他 fishId 的证明验签失败，App 将该名片按没有鲸屿处理，继续接收名片其余信息。岛屿证明信任 serialNo、githubId、dnaHash 和 fishId 这四个值。handle 与伙伴展示名由外层名片自签覆盖。DNA 哈希沿用 WhaleIslandDna 对固定顺序性状串的 SHA-256。v1 证明停止使用。

非空认领正文按 v2 规则处理：必须是可解析的 JSON，fishId 必须是 20 位小写十六进制字符串。坏 JSON、缺少 fishId 或格式不符均返回 400 `bad_request`。仅含空白的正文不视为空正文，也返回 400 `bad_request`。Worker 用 Bearer 中的 GitHub token 确认 GitHub 身份与 star 状态，配置密钥时为这次请求的 fishId 签署。举例的请求如下。

```http
POST /api/island/claim
Authorization: Bearer <GitHub token>
Content-Type: application/json

{"fishId":"0123456789abcdef0123"}
```

对于有效的 v2 请求，同一 GitHub 数字 ID 更换 fishId 后再次认领，响应绑定新的 fishId，序号、原 DNA、dnaHash 和 claimedAt 保留。没有配置密钥时响应仍含 fishId，并省略 workerSignature。公钥端点的 URL 和 keyId 沿用表中值，keyId 标识配置的公钥。App 发版前通过该端点核对实际公钥。

为兼容认领时不发送正文的旧版 App，POST 正文确实为空时仍按原有流程认证认领，包括 GitHub 身份与 star 状态校验。成功响应返回原有永久岛屿字段，不含 fishId，也不含 workerSignature，即使已配置签章密钥也不签发证明。等旧版装机量可以忽略后，由 owner 决定移除这条空正文兼容路径。

### 信箱、绑定和隐身

每个 fishId 有独立的 64 KiB 信箱，按原始密文字节累计。一个来源在同一收件箱中尚未确认且未到期的密文最多为 8 帧、16 KiB。来源按 clientKey 的 IPv4 地址或 IPv6 /64 分组，在入口散列后记账。达到任一来源限额后继续增加占用返回 429 `mailbox_full`，其他来源仍能使用全箱剩余空间。ack 和七天过期会释放对应来源的帧数与字节。旧数据中缺少来源归属的帧计入全箱容量，新投递按来源记账。返回 JSON 的 base64url 膨胀不计入容量。七天从服务端收帧时间算起；达到截止时间的帧在读、写和 alarm 清理中移除。拉取不会消费帧，处理方应在本地持久化业务结果后用 ack 确认。预期重复读取时以帧 ID 去重。

端到端载荷由 App 生成。使用仓库 dsh_remote 的 Noise_IK_25519_ChaChaPoly_SHA256 第一条握手消息；prologue 为 `dsh.fish.mail.v1\n{接收方 fishId}`。明文含 v、kind、from、at、body。接收方核对 from 名片自签、身份派生和握手解出的发送方静态 X25519 公钥。各类 body 如下。

| kind | body | 接收方处理 |
| --- | --- | --- |
| pair | `{"token":"…"}` | 邀请方检查邀请 token 的有效期和使用状态 |
| pair_ok | `{"token":"…"}` | 扫码方核对已认证的发件身份和正在等待的同一 token，成功后升为邻居 |
| pair_no | `{"token":"…","reason":"expired"}` | reason 可为 expired、used 或 invalid，扫码方记录对应拒绝原因 |
| card | `{}` | 新名片在 from 字段 |
| postcard | 本次手账与礼物字段 | reportForHostOwner、guestGift、hostGift、transcript、at、id |

POST 成功后，扫码方保留“等回应”记录。邀请方接受时回带同一个 token 的 pair_ok。邀请已过期、已经使用或无效时回 pair_no。收到已认证的 pair_no 后停止等待，界面保留 inviteExpired、inviteUsed 或 inviteInvalid 的原因，待用户看过后清理。24 小时没有回应时自动删除等回应记录。等回应期间再次扫描同一个人的新邀请，用新 token 替换旧 token。只有已认证且与当前 token 匹配的 pair_ok 才建立邻居关系。

App 的 CompanionSocialState.pendingPairs 使用 List<SocialPendingPair>，每项含 card、sentAt、refused（SocialFailure?）。acceptInvite 返回 Future<SocialPendingPair?>，dismissPendingPair(fishId) 清理用户已看过的记录。邀请面板打开时由界面每 5 秒调用一次 sync。

结契链接形如 `https://go.chimneys.ai/f#v1.{fishId}.{X25519公钥}.{Ed25519公钥}.{token}`。token 是随机 16 字节，App 管理 30 分钟有效期及一次性消费。浏览器收到的 HTML 对所有邀请相同，页面只把片段交给 `dshgo://go.chimneys.ai/f#…`，下载地址是 `/download`。

名片直接读取对应的 Durable Object。PUT/DELETE 成功后，新到达该对象的读取能看见变更。已有副本按 HTTP 缓存新鲜度处理：一个客户端可以在 60 秒内继续看到撤下的旧名片，也可能因旧 404 暂时看不到新名片。Worker 没有额外写入各地 Cache API。60 秒表示正常在线 HTTP 缓存的鲜活期；离线或明确允许使用过期响应的客户端可继续显示旧内容。撤卡无法收回已保存到对方设备的内容。签名收信与 ack 的回包均禁止存储。

### 异步串门

新串门沿用同一加密信箱和完整发送方名片。只有本地已结契邻居的帧能推进串门；会话保存双方选定时的签名名片快照，后续帧还要匹配该会话的 fishId、Ed25519 与 X25519 公钥。会话 `id` 是随机 16 字节的无填充 base64url。接待方的本地键加入访客 fishId，避免不同邻居的同名会话互相覆盖。

| kind | body 的全部字段 | 含义 |
| --- | --- | --- |
| `visit_open` | `id, startedAt, hostStamp, gift, note, guestGift, text` | 访客第一句 G0；hostStamp 必须等于接待方当前已发布名片的 updatedAtMs |
| `visit_reply` | `id, turn, text, giftName` | turn 为 1、2、3，依次是 H0、G1、H1；每封只携带下一句 |
| `visit_end` | `id, at, realCount, guestGift, hostGift, transcript, reportForHostOwner` | 访客锁定的完整四句及其真实前缀长度 |

所有字段都必须存在，不接收附加字段。note 可以为 null；giftName 只在 turn=1 时是非空回礼名，其余回合必须为 null。gift 是 VisitGift 的枚举名，空手 `none` 的 guestGift 固定为空字符串；其他伴手礼在 G0、回礼在 H0 确定，随后不能更改。文本每句至多 120 个 grapheme，礼物名和附言至多 40 个 grapheme，并通过公开文字脱敏边界。时间字段是 0 至 8640000000000000 的整数毫秒；接待方按本机接纳开场的 admittedAt 计配额，按本机接纳终局的 finishedAt 记回忆事件时间，不采用对方自述时间。重试总结或写记忆不刷新原 finishedAt。

transcript 恰有四个 `{speaker,text}`，speaker 严格为 guest、host、guest、host。realCount 是 0 至 4 的整数，表示终局前缀中已被双方确认的真实对白。realCount=4 时 reportForHostOwner 必须为 null；其余情况必须是非空的兼容留言。接收端不从模型自述推断来源。

访客每接纳或生成一条真实台词，就延长自己的前缀。接待方发出的 H0、H1 暂时未被访客确认：接待方在 G0/H0 后保存 realCount=1，在 G1/H1 后保存 realCount=3。接待方生成 H1 后仍等待 visit_end，不能先把自己的四句定为最终手账。访客收到有效 H1 后关闭会话；若本机在同步或模型返回时观察到已达到出发后 24 小时，则先持久化 fallback、取消当前生成，再补足缺失的后缀。已经确认的台词与礼物保持原文。

终局只能认证接待方实际保存过的 host 台词，不能把从未生成的 host 台词声明为真实。访客的合法终局可以替换接待方尚未被确认的 H0/H1 后缀；不能替换已经承诺的前缀。接纳终局会取消同会话仍在运行的旧回合。closed/done 不再接受迟到回合或第二份终局。每步通过本地 revision 比较后写入，台词与待发密文在同一事务中落库；归档、收据和终局待发帧也在同一事务中落库。丢失 POST 响应时重发已经保存的密文，不重新生成台词。

旧客户端会忽略未知 kind。访客补完时同一事务排入 visit_end 和同 id 的旧式 postcard，供旧客户端收取。两封可以乱序：已有会话的接待方可先把合法旧式 postcard 作为终局，但只保留本地已经确认的 realCount，其余句子的记忆来源标为 simulated；后来的 visit_end 不升级来源或替换手账。只有旧式 postcard、没有会话的客户端沿用既有手账收据去重。访客永久离线时，接待方可能一直等不到终局；这里不承诺在无消息条件下仍能得到双方一致且必定完成的手账。

grapheme 上限不能单独保证 8 KiB 上限。控制器在接纳每个新前缀前，把既有台词和礼物原样放入完整终局，给缺失字段预留非空占位，并按实际 JSON UTF-8 加 Noise 的 96 字节开销核对可完成性。容不下的新增台词不进入已接受前缀；生成失败也不会留下永远无法发送的 closed 会话。真正发送的每封仍须通过完整 8 KiB 校验，过长报告可以明确重试。名片本身允许 8 KiB，不代表整张名片再加信箱载荷一定可发送。

正常互聊为访客方向 G0、G1、end 三帧，接待方向 H0、H1 两帧；补完还可能多一封兼容 postcard。单来源容量累计同一公网地址分组下的所有未确认帧，重复投递和其他会话也会占用，不能仅凭这一次的帧数承诺始终不满。429 保留本地 outbox，等待后续同步重试；不因为满箱重新调用模型。

App 的 receiveGuests 默认 true，shareVisitMemories 默认 false。关闭接待或隐身会暂停接待生成与未发送的接待回合；恢复后沿用已经提交的回复。换伙伴或移除邻居取消旧会话。已明确失败的模型结果在当前控制器实例内按会话 revision 暂停，hasRetryableVisits 向界面暴露这一状态，后台 sync 与 acknowledgeHomecoming 不自动重复付费；主人明确调用 retryVisit 可重试。模型回答与本地落库之间进程崩溃仍可能重复模型请求，不提供供应商侧 exactly-once 保证。

回忆写入通过独立 SocialVisitMemory 接口，默认连接与小屋共用的 companionMemoryOwnerProvider，按绝对 support/companion 目录惰性开库。接纳会话时捕获原 archive、control revision、character ID 和包含交接序号的完整角色归属；结束后用稳定事件 ID 写本角色的 episode / our_story，来源为 social_visit。双方台词仅作为引用，来源分别为 local、peer、simulated，不写 memory_messages，不触发主人指令抽取，也不冒用屏幕、通知或手工事件。

SocialStore 的 memory_pending 保留原 scope、结束时间和已格式化正文；真实记忆库的 memory_social_visit_receipts 与卡片同事务落库。完成写入后才清 pending；两步之间崩溃可安全重试。删除卡片使收据 card_id 置空，旧事件不能重建；发生忘记、角色交接或档案替换后，旧任务不得重取新授权。临时开库或写锁失败保留待写；重启时未开库不等于授权撤回。未接纳本机开场的兼容 postcard 只进既有手账，不将来信的模拟台词补造成一次本机接待回忆。

本机近况仅在 shareVisitMemories 开启时从 memoryRetrievalCandidates 挑选当前角色可召回的一条，不以对方话语作为 explicitUserInput；控制器脱敏后最多传 120 个 grapheme，回包采用前仍核对原 scope 和开关。普通聊天的召回另受原有整块长度预算约束，过长社交原话仍完整保存在记忆页和候选中，不保证每次聊天都选入。

## 计数、限额与错误

online 计入从当前快照时间向前 5 分钟（含边界）出现过的本日设备，today 计入该日所有去重设备。两项都由同一份快照产生。权威对象以持久化的最近快照时间为下界；壁钟回拨时，返回的 at 暂停在这个下界，旧日设备码不进入新日账本。当壁钟追上后继续向前。这也适用于对象从存储中重启。客户端可能在午夜后读到仍在 15 秒鲜活期内的上一日 GET 响应，显示“今日”前可用 at 判日。设备码来自 StatsSalt 的当日随机盐及地址分组和 User-Agent 的 HMAC；盐不可用时只读取人数。共享同一公网地址和 UA 的手机可能合并，跨天的码不能直接比较。

| 操作 | 配置 | 范围 |
| --- | --- | --- |
| 脉搏读写合计 | READ_LIMIT 42002，120 次/60 秒 | 每地点，每 IPv4 地址或 IPv6 /64，脉搏前缀 |
| 认领 | UPLOAD_BURST 42001，5 次/60 秒 | 每地点，每地址分组，认领独立前缀 |
| 投信短时 | FISH_MAIL_LIMIT 42005，20 次/60 秒 | 每地点，每地址分组 |
| 投信一小时 | FishMailQuota，滚动 128 封或 256 KiB | 按地址分组跨收件箱、跨地点统一记账 |
| 单来源在单收件箱的未确认存量 | 8 帧且至多 16 KiB | 同一 IPv4 或 IPv6 /64 分组，ack 或过期即释放 |

小时额度按通过大小校验且获准的尝试计，满箱投递也占用预算；无效或超长帧不进入小时账本。短时绑定沿用现有限流器的故障时放行规则，小时账本不可达时投递失败。

| HTTP | 业务错误 | 处理 |
| --- | --- | --- |
| 400、405 | bad_request | 检查方法、正文、ACK 数组和空帧 |
| 401 | bad_signature | 核对密钥、fishId、名片、签名原文与重复签名 |
| 401 | stale_request | 校准客户端时间，重新签名 |
| 404 | not_found | 名片不存在或已隐身；也用于不存在的接口/公钥 |
| 413 | too_large | 缩小帧、名片或超长请求 |
| 413 | mailbox_full | 全箱达到 64 KiB，等收件方确认或过期 |
| 429 | mailbox_full | 本来源在此箱达到 8 帧或 16 KiB，等确认或过期 |
| 429 | rate_limited | 延后重试 |

应用还需区分 HTTP 5xx 与“名片不存在”。基础设施或绑定故障可导致 5xx；这类响应不能作为删除或确认成功的依据。原有认领接口保持其既有认证和注册表错误语义。

## 部署与本地验收

1. 合并配置时保留 v1–v3，按序应用 v4 OceanPulse 和 v5 BlindMailbox、FishMailQuota 的 SQLite DO 迁移。绑定分别为 OCEAN_PULSE、BLIND_MAILBOX、FISH_MAIL_QUOTA；保留既有 STATS_SALT 与 WHALE_ISLAND_REGISTRY。新限流命名空间是 42005。静态资源的 run_worker_first 包含 /api/* 和 /f。
2. 在 services/share-worker 中运行下列命令生成签章密钥。参数是仓库外、尚未存在的文件。工具打印公钥，私钥保存为无填充 base64url 编码的 PKCS#8 DER 文件。将公钥交给 App 发行方。
3. 按现有部署流程使用实际账号和 QUOTA 配置；scripts/cloudflare.sh 的 wrangler_config 会保留新增的 DO 和限流条目。部署后可按现有凭据流程用 wrangler secret put ISLAND_ATTEST_KEY 从私钥文件读取；不配置时，原有认领仍可使用。GET attest-key 的 publicKey 应与工具输出一致。
4. 本地 Node 依赖按锁安装。先从仓库根运行回放页生成，再进入 Worker 目录运行 build、typecheck、test。启动本地 wrangler dev 后，在 packages/dsh_remote 中准备 Dart 依赖并执行演练脚本。演练先在本地生成两份独立身份，通过 HTTP 托管名片、双向投递密文、收信、ack 和隐身。Noise 加解密和验签都在客户端完成。

```sh
mkdir -p "$HOME/keys"
node scripts/island-attest-key.mjs "$HOME/keys/whale-island-v1.pk8"
```

从 Worker 目录使用部署方既有凭据导入密钥，例如下列命令在 Bash 子 shell 中使用项目生成的临时账号配置。CF_TOKEN_FILE 指向既有部署凭据文件。

```sh
(
  source scripts/cloudflare.sh
  wrangler_config
  wr secret put ISLAND_ATTEST_KEY < "$HOME/keys/whale-island-v1.pk8"
)
```

```sh
# 仓库根
python3 app/tool/make_replay_viewer.py
cd services/share-worker
npm ci
npm run build
npm run typecheck
npm test
```

```sh
# packages/dsh_remote；本地 Worker 已启动
# 与 pubspec.lock 的 hosted URL 保持一致；当前锁定以下镜像。
export PUB_HOSTED_URL=https://pub.flutter-io.cn
dart pub get --enforce-lockfile
dart --packages=.dart_tool/package_config.json ../../services/share-worker/scripts/fish-mail-e2e.dart
```
