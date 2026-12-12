# FDE Agent

**文件即状态的长跑 Agent 骨架。** 给会「自己停下来」的 LLM Agent 一套可审计的长跑契约：唯一动作、闸门、死路台账、单写者锁、心跳与守夜。

> A file-backed state machine for long-running LLM agents — stop conditions, gates, a dead-end ledger, a single-writer lock and a watchdog. PowerShell 7+, no dependencies.

---

## 为什么需要它

长跑 Agent 失败，通常不是模型能力问题，而是三个工程问题：

1. **自己停。** Agent 的一轮对话，只在「输出一段没有工具调用的文字」时结束。写了总结、请示、进度汇报，这一轮就交出去了。把 `RUN UNTIL: 23:55` 写进文件不会驱动任何东西——**时间不是定时器**。
2. **压缩后失忆。** 上下文被摘要替换后，Agent 不记得干到哪、试过什么、哪些路不能碰，于是重复劳动、重复踩坑。
3. **多入口互撞。** 用户消息、定时任务、子 Agent 同时动手，后写的覆盖先写的。

这套骨架把状态全部放到磁盘，用**命令和退出码**约束行为，而不是靠提示词自觉。

## 五个文件就是全部状态

| 文件 | 作用 |
|---|---|
| `state/NOW.md` | 唯一事实源：目标、`RUN UNTIL`、当前终态、下一个动作。硬上限 80 行，压缩后先读它 |
| `state/QUEUE.jsonl` | 待办队列，每行 `{id, action, accept, status, par}` |
| `state/DONE.jsonl` | 完成 / 阻塞流水；每条必须带**证据**或**下一步** |
| `state/DEADENDS.jsonl` | 验证过的死路，`retry_forbidden=true` 之后不得重试 |
| `state/CONSTRAINTS.json` | `facts`（已经确认、不许再问用户的事实）+ `gates`（写操作前必过的闸门） |

运行时还会生成 `LOCK.json`（单写者锁）、`BEAT.jsonl`（模型侧心跳）、`heartbeat.json`（墙钟心跳）、`STALL.log`（断流记录）、`NEEDS_WAKE.txt`（叫醒指令）。**这些都不进版本库。**

## 命令

```powershell
pwsh ./fde.ps1 resume                 # 唯一的下一个动作 + 当前禁止动作
pwsh ./fde.ps1 gate -k price_aed -v 499
pwsh ./fde.ps1 commit -i q-0001 -e "店1 新品 10 个全部 live，回读 210/218"
pwsh ./fde.ps1 block  -r "会话 401" -n "等重登后先跑 _q19_issues 验会话"
pwsh ./fde.ps1 deadend -p "详情页 Enter Stock + Save" -w "写入不生效，16 组接口全 404"
pwsh ./fde.ps1 tick                   # 唯一合法收工判定
pwsh ./fde.ps1 loop                   # 长跑闸门：CONTINUE / IDLE / STOP
pwsh ./fde.ps1 acquire -i run-1211 -n 90
pwsh ./fde.ps1 release -i run-1211
pwsh ./fde.ps1 agent -n fde           # 项目 Agent 进场引导卡
pwsh ./fde.ps1 spawn -p fde -i "回读两店未 live SKU"
pwsh ./fde.ps1 status
```

退出码就是给自动化用的契约：

| 命令 | 0 | 1 | 2 | 3 | 4 | 5 |
|---|---|---|---|---|---|---|
| `tick` | 继续干 | 允许收工 | — | — | — | — |
| `loop` | 继续 | 允许收工 | — | — | 空转，必须补任务 | — |
| `gate` | PASS | FAIL | 闸门未定义 | — | — | — |
| `acquire` | 拿到锁 | — | — | — | — | 已被占用 |
| `release` | 释放 / 无锁 | — | — | — | — | 不是持有者 |

## 快速开始

```powershell
git clone <your-repo> fde-agent && cd fde-agent

# 1. 生成运行态文件（示例 → 真实）
pwsh ./tools/init.ps1

# 2. 编辑 state/NOW.md，写上你的 RUN UNTIL 和第一个动作
# 3. 编辑 state/CONSTRAINTS.json，定义你的闸门
# 4. 开始
pwsh ./fde.ps1 status
pwsh ./fde.ps1 tick
```

完整用法（字段说明、退出码、闸门表达式、排障）见 [docs/USAGE.md](docs/USAGE.md)。

## 三条不能破的规则

1. **每一轮以工具调用结尾。** 收尾前跑 `tick`：`RUN: CONTINUE` 就接着做 `ACTION:`，不许写总结收工。
2. **成功 `commit -e 证据`，受阻 `block -r 原因 -n 下一步`。** 只报卡点、不给下一个动作，视为没做完。
3. **写外部系统前必过 `gate`。** `GATE FAIL` 一律不执行；试过并失败的路径立刻 `deadend`，之后不得重试。

## 目录

```
fde.ps1                 # 状态机：resume/gate/commit/block/deadend/tick/loop/lock/agent/spawn
fde_runner.ps1          # 墙钟守夜：60s 心跳，断流写 STALL
fde_watchdog.ps1        # 独立进程守夜：60s 心跳 + NEEDS_WAKE.txt
open_store.ps1          # 按 config 拉起带 CDP 端口的浏览器（可选）
config/stores.example.json
state/*.example.*       # 模板
docs/LOOP_CONTRACT.md   # 为什么 Agent 会自己停，以及怎么防
docs/ARCHITECTURE.md    # 状态机与轮次生命周期
docs/USAGE.md           # 从零到跑通：安装、命令、字段、排障
tools/init.ps1          # 模板落地
tools/prepublish-scan.ps1  # 发布前敏感信息扫描
```

## 它不是什么

- **不是一个 LLM，也不是一个平台 SDK。** 它是一层壳：任何能执行 shell 命令的 Agent runtime 都能接。
- **不含任何平台适配器。** 浏览器 CDP 脚本、平台 API 封装、选品/货源/定价数据都在业务侧，请放在私有仓库。
- **不替你决定业务规则。** 闸门和 `facts` 要你自己写，写错等于没闸门。

## 安全

仓库内**不含**任何真实店铺号、账号、Cookie、浏览器配置或经营数据。提交前请跑：

```powershell
pwsh ./tools/prepublish-scan.ps1
```

它会扫描店号 / 广告账户 / 仓库号 / 邮箱 / 手机号 / 绝对路径 / 平台商品链接 / 私钥特征，命中即非零退出。

**绝对不要提交**：`**/.chrome_profile/`、`Cookies`、`Login Data`、`*.env`、`state/` 下的真实运行文件、任何后台截图。

## License

MIT，见 [LICENSE](LICENSE)。
