# 蜂巢：Agent 之间的通信与协作

Claude、Codex、DSH 和其他 Agent 在同一台主机上地位相同：能互相提问、留言，也能进一个群一起做完一件事。手机看得到全过程，也是群里的一员。没有固定的中心设备，也没有总管 Agent。

| 层 | 管什么 | 代码 |
|---|---|---|
| 流 | 设备之间怎样把内容送到、断线后怎样接上 | `lib/hive/feed.js`、`node.js`，App 侧 `hive/feed.dart`、`node.dart` |
| 交谈 | Agent 怎样互相提问而不卡死 | `lib/agents/peers.js`、`peer-tools.js`、`peer-server.js` |
| 群 | 几个 Agent 怎样一起做一件事 | `lib/hive/room.js`、`lib/agents/rooms.js`，App 侧 `hive/room.dart` |
| 界面 | 让人看懂、能插手 | `app/lib/ui/hive/`、`app/lib/ui/chat/widgets/peer_message.dart` |

`lib/` 在 `runtime/agent-host` 和 `runtime/bridge/dsh-go-bridge` 各有一份，内容必须相同；桥多一个 `dsh-peer.js`，让 DSH 会话也成为其中一员。电脑上没有桥，DSH 用自己的 ACP 模式（`dsh --profile acp`）加入，在列表里是 `acp:dsh`；已经有桥的主机不再列它。

## 流

一条流只有一个写入者，只在末尾追加，可以从任意位置接着读。会话、动态、群的记录都是流。两个节点之间只有五种帧：

| 帧 | 含义 |
|---|---|
| `['node', id, seq, links, boot]` | 节点的名片，更新时转发 |
| `['open', ch, feed, {epoch, after, mark, done}]` | 从某个位置开始读 `节点/名字` |
| `['data', ch, entries, {head, epoch, floor}?]` | 内容；带 `epoch` 表示从头来；`entries` 为 `null` 表示没有这条流 |
| `['ack', ch, epoch, done]` | 到这里为止都处理完了 |
| `['close', ch]` | 不读了 |

条目是 `[位置, 内容, 备注?]`。备注 `k` 是键，`x: k` 取代这个键以前的所有条目，所以读得慢的一方只收到仍然有用的。落盘的流还带写入者这次运行的标记 `b`：位置和标记都相同，两份拷贝才算一致。

App 在 Agent 通道上发 `{op:"link", node}`，主机回 `{node}`，之后同一个连接上的数组就是帧。Remote 走 `agentBackends/watch` 的 `{node}` 和 `agentBackends/call` 的 `{op:"frames"}`。旧主机回 `unknown-op`，App 改用原来的附着方式。

## 交谈

每个会话都有一个地址（`codex/…`、`dsh/…`）和同一组工具。外部 Agent 通过 MCP 服务 `peers` 得到它们，DSH 会话得到 `peers`、`peers_send` 等同名工具。

| 工具 | 作用 |
|---|---|
| `peers` | 看有哪些 Agent 和已经打开的会话 |
| `send` | 提问、留言、回答、撤回；`to` 可以是 Agent 名、地址、群或群里的成员 |
| `wait` | 等回答，最长 150 秒；期间别人问你，会先递给你 |
| `read` | 读另一个会话最近的消息，或读一份被截短的回答的全文 |
| `work` | 群和任务，见下 |

规则：

- 一次提问属于发出它时正在处理的事，所以提问之间是一棵树。
- `wait` 会交出它等的回答、别人的提问，以及先前搁下、现在答案齐了的提问。收到的提问没回答，就会再递一次。
- 不等也可以：结束这一轮，有了回答会被叫醒。
- 一轮的最后一段话就是对这一轮所为提问的回答。没回答也会告诉对方，每个提问都有结果。
- 一次请求最多引出 20 次提问，用完就停下来告诉人。留言不叫醒任何人。
- 没有在等的回答却去 `wait`，会得知眼下该做什么：自己的任务做完了就交，空着的可以拿，别盯着别人的进度。
- 消息的**第一行写结论**，细节在后。界面的摘要就是这一行。超过 4,000 字的回答先给开头，`read(from: "a7")` 取全文。

消息不携带权限。每个 Agent 能动什么仍由它自己的会话设置决定，Agent 不能替人批准。

## 群

群就是成员写下的记录，别的什么都不是；样子由记录按固定规则算出来，所以拿到同样记录的人看到同样的群，与到达顺序无关。规则写在 `room.js` 开头，`room.dart` 是同一套，由 `test/fixtures/room_conformance.json` 的录像核对。

```
{id, at: [逻辑时钟, 节点], time, by, …}
  open  {title, cwd}             这个群要做什么
  seat  {id, agent, node, label} 一个成员
  say   文字, to: [成员]          不写 to 就是对所有人
  add   {id, title, details, steps, needs} 一件任务；title 给人看，details 给做的人看
  task  id, on: 上一次改动, change 任务的改动：state 为 open、doing、need、done
  paused 是否都停下了
  trouble 某个成员为什么做不下去
```

每次改动都写明是在哪一次改动之上做的。两个人互不知情地改了同一件任务时，走得更远的那条算数：先看做没做完，再看步数，再看先后。没有锁；多出来的一份结果也会留着。

主机只做不花模型额度的事：

- 一件没人做的任务，每次给一个空闲成员看，每人一次；它答复之前替它留着。有人做完一件事，没接过的人可以重新看一遍。
- 谁都不接、也没人在忙时，点名交给一个人，只点一次；还是不行就留给人，界面写「停在…」。
- 手里有任务却停下来的，提醒一次；再停，任务放回去。
- 操作没被允许的成员会得知这一点，再想别的办法，群不因此停下。
- 人说的话叫醒对应的成员；Agent 对所有人说的话不叫醒谁，下次做事时一起看到。
- 做不下去的成员会在群里写明原因，手里的活转给别人。第一个成员做不下去，就由下一个来分工。
- 全部做完后，请第一个成员检查整体并说明结果。
- 人停下任何一个成员，整个群都停住，等人再开口。
- 来回满 60 次而人一直没说话，停下来问要不要继续。

`work` 的参数：`title`+`with` 开群；`add` 加任务；`take` 认领；`step` 报进度；`done` 完成；`drop` 放回；`ask`+`options` 请人决定。每次都返回当前的任务和上次之后的新消息；`details` 只给正在做或可以认领的那一位。

成员自己的待办清单就是任务的进度：手里有任务时更新清单，步骤跟着变，不用另外报。

### 主机发布的流

| 流 | 内容 |
|---|---|
| `节点/hive` | `{here:{id,name,agents,sessions}}`，以及每个群一条 `{room,title,cwd}`；在忙的会话带 `doing:{name,args}`，是它正在调用的工具和对象（文件、命令、查询，每项最多 200 字） |
| `节点/talk` | 群外的来往：`{time,from,to,kind,text,ask?}`，`kind` 为 `ask`、`answer`、`silent`、`note`；留最近 500 条 |
| `节点/t/<群>` | 群的全部记录 |

记录写在 `<数据目录>/hive/`：`id`、`talk.jsonl`、`rooms.jsonl`。30 天没有动静的群在启动时清掉。主机重启后群和成员的会话都在，但没人说话就不会自己动起来。

### 人的操作

在 Agent 通道（或 Remote 的 `call`）上：

| op | 参数 |
|---|---|
| `room-open` | `text`、`agents`、`title?`、`cwd?` → `{room}` |
| `room-say` | `room`、`text`、`to?` |
| `room-add` | `room`、`title`、`to?` |
| `room-assign` | `room`、`task`、`to` |
| `room-answer` | `room`、`task`、`text` |
| `room-stop` | `room` |
| `peer-defaults` | `defaults`：各 Agent 新会话的模型、模式等，群里叫来的成员沿用 |

## 界面

- **蜂巢页**：一台设备是一小片蜂巢，一个 Agent 占一格；同一个 Agent 同时在做几件事，就多占几格。格子里的蜜是任务进度，边上转的光表示在忙，三个点表示被问到了，「?」表示在等人。消息沿着格子之间的缝隙走。时间条可以回看最近一小时，画面由同一批记录按时间重算。没有东西在动时，画面不重绘。
- **群页**：任务钉在上面，写着谁在做、正在改哪个文件或跑哪条命令；点开能看步骤、补一句、指定谁来做。长消息先显示第一行。等人决定的问题、等人允许的操作固定在输入框上方。
- **对话里**：别的 Agent 发来的话是带它标志的气泡；一轮里的来往合成一条「对话条」，不收进过程里。
- **伙伴**：她能替人开群、传话，有事时用自己的话告诉人，见 [companion.md](companion.md) 第 6 节。

## 现在还没有的

- 主机之间直接相连。记录格式和算法已按多台主机设计，但群的成员目前都在同一台主机上。
- 朋友的设备。
- 各成员用各自的工作区；现在靠约定「不同的任务不碰同样的文件」。

## 验证

```sh
node --test runtime/tests/hive-*.test.mjs runtime/tests/room-conformance.test.mjs \
  runtime/tests/agent-peers.test.mjs runtime/tests/agent-rooms.test.mjs
(cd packages/dsh_client && dart test test/hive_test.dart test/room_test.dart test/hive_watch_test.dart)
(cd app && flutter test test/hive)
```

`RUNS=2000` 让 `agent-rooms` 多跑随机场景。录像用 `UPDATE_ROOM_CONFORMANCE=1`、`UPDATE_HIVE_CONFORMANCE=1` 重新生成。
