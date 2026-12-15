# DSH Go 桌面版

装上就是一台主机：找到或装好这台电脑上的 DSH、Claude、Codex、agy 等 Agent，手机扫一下码就连上，几台设备上的 Agent 可以进同一个群（[蜂巢](agent-hive.md)）。和手机 App 是同一份 Flutter 代码，先做 Windows，macOS、Linux 之后跟上。

## 三块

| 块 | 在哪里 | 管什么 |
|---|---|---|
| 主机 | `runtime/agent-host`（[独立 Agent 主机](agent-host.md)），随桌面版带着 Node | 起 Agent、记会话；新增：找到并启动 DSH、网关 |
| 网关 | 主机里的 `lib/gateway/` | 配对、认设备、加密、把连接送到主机和 DSH |
| 界面 | `app/`，桌面部分在 `app/lib/desktop/` | 标题栏、托盘、宽屏布局、首次设置、配对 |

关掉窗口主机照跑；界面只是它的一个客户端，和手机一样。

## 一种电脑，两种到法

`HostKind.computer` 指一台有主机的电脑，`HostRef.computer(id)`。这台电脑的 id 是 `this`，配对过的电脑用它的公钥指纹。两者的区别只在怎样到达：

- 这台电脑：读 `~/.dsh-go/agents/host.json`，直接连 `127.0.0.1`。没装就从 App 自带的文件装上并启动。
- 配对的电脑：经过网关的加密连接，在本机开一个转发端口。

到达之后走的是同一套 HTTP 和 WebSocket 接口，所以对话、Agent、蜂巢不区分它们。

DSH 是可选的：`GET /dsh-go/v1/dsh` 说它在不在；`POST {"action":"start"}` 找到并启动（`dsh web --host 127.0.0.1 --port 0 --no-open`，已经在跑的就用它），回 `{v:1, installed, version, running, port, token}`；`{"action":"install"}` 装上。没有 DSH 的电脑照样能用其他 Agent。用户自己的 DSH 设置和密钥不改。

## 网关

### 连接

一条可靠的字节流（先是局域网 TCP，以后的 P2P 和中转也是它），里面是 `u16` 大端长度加一条 Noise 消息。握手用 `Noise_IK_25519_ChaChaPoly_SHA256`，prologue 是 `dsh-go-gateway/1`：发起方事先知道主机的公钥，双方的长期密钥就是身份，没有账号。

握手的两条消息各带一段 JSON：

| 方向 | 内容 |
|---|---|
| 发起 → 主机 | `{v:1, name, platform, pair?}`，`pair` 是配对口令 |
| 主机 → 发起 | `{v:1, name, id, platform, version, token}`，或 `{v:1, error}`，然后关闭 |

`error` 是 `unknown`（没配对过或已移除）、`expired`（口令过期或用过）、`version`。`token` 是主机 HTTP 接口的令牌，只在加密连接里给。

发起方握手一完成就发一个 ping；主机收到第一条能解开的传输消息后才把它当作已连上，所以重放录下的握手消息顶不掉在线的连接。

握手之后每条消息是 `u8 类型 + u32 大端流号 + 内容`：

| 类型 | 名字 | 内容 |
|---|---|---|
| 0 | open | `{service}`：`agents`（主机自己的端口）、`dsh`、`hive` |
| 1 | data | 字节 |
| 2 | end | 这一侧写完了 |
| 3 | reset | 出错或不要了，内容是原因 |
| 4 | credit | `u32`，再允许对方在这条流上发这么多字节 |
| 5 / 6 | ping / pong | 流号 0 |

发起方开的流用奇数，主机开的用偶数。每条流起始额度 256 KB，收的一方消化后归还。20 秒没有任何消息就 ping，再过 20 秒没回应就断。一条慢的流不能拖住别的流。

### 配对

主机生成口令，5 分钟有效、只能用一次，二维码和可复制的链接是同一个东西：

`dshgo://pair?v=1&k=<公钥 base64url>&s=<口令 base64url>&n=<名字>&a=<ip:port>,<ip:port>`

扫码的一方依次试这些地址，把口令放进握手。成功后双方互相记住公钥，以后只认公钥。任何一方都能移除对方，移除后马上断开。

主机默认不对外监听。第一次打开配对页才开始监听，配对过设备就一直开着；移除最后一台设备就关掉。

### 找回来

电脑换了地址时，App 向局域网广播 `{"dshgo":1,"find":"<公钥 sha256 前 16 位 hex>"}`（UDP 47115），认得自己的主机单播回答 `{"dshgo":1,"here":"…","port":n}`。回答只是线索，身份仍由握手确认。拨号出去的电脑连不上时也这样问（子网广播地址和 255.255.255.255），握手成功后才记下新地址。

### 电脑之间

两台电脑配对后直接连一条 `hive` 流（每行一个 JSON 的蜂巢帧，放行规则和经手机时相同：`hive`、`t/…`、`to/…`），手机不在也能一起干活。手机连着两台电脑时可以替它们牵线：向一台要配对链接，交给另一台的 `POST /dsh-go/v1/gateway {"action":"join","link"}`。

### 接口

`/dsh-go/v1/gateway`，只给持有主机令牌的一方：

- `GET` → `{v:1, id, name, listening, port, addresses, pairing: {link, expires}|null, devices: [{id, name, platform, kind: "app"|"computer", online, path: "lan"|"p2p"|"relay"|null, lastSeen}]}`
- `GET ?watch=1` → 同样内容的 SSE，变了就发
- `POST {"action":"pair"}`、`{"action":"cancel"}`、`{"action":"join","link"}`、`{"action":"rename","name"}`、`{"action":"remove","id"}`

### 以后

不在一个网络时的 P2P 和中转换的只是字节流，握手以上都不动。中转看到的是密文。

## 界面

参考现有的设计系统（`AppMotion`、`AdaptiveLayout`、`docs/design/polish-guide.md`），克制、信息密度高、不花哨。

- **窗口**：自绘标题栏 40 高，和背景融为一体，右边是系统按钮；最小 880 × 600；记住大小和位置。关闭按钮默认收进托盘，主机继续跑。
- **左栏**（可折叠到 68）：`对话 · 蜂巢 · 设备 · Agent`，下面是会话列表，最底下是这台电脑的状态。选中的底色滑过去，不跳。
- **中间**：自己的导航栈，进设置、详情时左栏不动。阅读内容有最大宽度，蜂巢和看板用满。
- **右栏**：对话详情、群的看板。
- **蜂巢宽屏**：左边群列表，中间蜂巢图，右边动态，一屏看全。
- **鼠标和键盘**：悬停有反馈；右键等于长按；`Ctrl+K` 搜索、`Ctrl+N` 新对话、`Ctrl+1…4` 切换、`Ctrl+B` 左栏、`Ctrl+,` 设置、`Esc` 返回；Enter 发送、Shift+Enter 换行。
- **首次打开**三步：扫描这台电脑（Agent 一个个亮起来，已登录、要登录、可安装）→ 扫码连手机（可跳过）→ 开始。不要求先装 DSH 或填 Key。
- **设备页**：左边二维码，右边已连设备；扫上的一刻二维码化成那台设备。

手机专属的功能（手机操控、悬浮宠物、看屏、系统灵动岛、手机运行环境）在桌面上不出现。
