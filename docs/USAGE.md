# 使用说明

> 目标：10 分钟从 clone 跑到第一轮可审计的长跑。本文讲「怎么用」；为什么这样设计见 [LOOP_CONTRACT.md](LOOP_CONTRACT.md)，状态机与失败模式见 [ARCHITECTURE.md](ARCHITECTURE.md)。

## 1. 它是什么，不是什么

`fde.ps1` 是一层壳：不调用模型、不发网络请求，只根据磁盘上的状态回答两个问题——**现在唯一该做哪件事**、**现在能不能收工**。

- 是：长跑契约、状态机、闸门、死路台账、单写者锁、心跳与守夜。
- 不是：Agent runtime、LLM 客户端、平台 SDK、重试框架。

任何能执行 shell 命令的 Agent 都能接（见第 10 节）。

## 2. 环境要求

- PowerShell 7+（`pwsh`）
- Windows / Linux / macOS；守夜的进程探测在 Windows 上最完整
- 无第三方依赖，不需要数据库、Node、Python

```powershell
$PSVersionTable.PSVersion   # 需要 7.x
```

## 3. 安装与初始化

```powershell
git clone https://github.com/TZP941/fde-agent.git
cd fde-agent
pwsh ./tools/init.ps1
```

`init.ps1` 把模板复制成运行文件，**已存在则跳过，不覆盖**：

| 模板 | 生成 |
|---|---|
| `state/NOW.example.md` | `state/NOW.md` |
| `state/QUEUE.example.jsonl` | `state/QUEUE.jsonl` |
| `state/DONE.example.jsonl` | `state/DONE.jsonl` |
| `state/DEADENDS.example.jsonl` | `state/DEADENDS.jsonl` |
| `state/CONSTRAINTS.example.json` | `state/CONSTRAINTS.json` |
| `state/AGENTS.example.json` | `state/AGENTS.json` |
| `config/stores.example.json` | `config/stores.local.json` |

`.gitignore` 已排除 `state/*`（示例除外）、锁、心跳、日志、截图、`*.local.json`。**运行态默认不进版本库**；如果团队要共享状态，自己改 `.gitignore`，并确认不含敏感信息。

## 4. 五分钟跑通第一轮

### 4.1 写终点与 RUN UNTIL

编辑 `state/NOW.md`：

```markdown
# NOW · 文档索引

## 目标
把 30 篇笔记整理成 index.md，验收：条目数 = 30。

## RUN UNTIL: 2026-01-01 18:00

## 当前终态
- 尚未开始

## 下一个动作（只准 1 个）
扫描 notes/ 目录，生成 index.md 初稿；判据：index.md 存在且含 30 行 "- "。

## 已知死路
- 无

## 新知识
- 无
```

`RUN UNTIL` 行必须匹配 `RUN UNTIL: YYYY-MM-DD HH:MM`（24 小时制）。没有这一行，`tick` 直接返回 `RUN: STOP`，视为未授权长跑。

### 4.2 定义闸门

编辑 `state/CONSTRAINTS.json`：

```json
{
  "version": 1,
  "facts": [
    {
      "id": "notes_dir",
      "value": "笔记在 notes/，Markdown 格式",
      "askable": false,
      "source": "user 2026-01-01"
    }
  ],
  "gates": [
    {
      "id": "count_ok",
      "expr": "value >= 30",
      "on_fail": "条目不足，继续补",
      "applies_to": ["commit"]
    },
    {
      "id": "evidence_ready",
      "expr": "value == true",
      "on_fail": "没有证据不许 commit",
      "applies_to": ["commit"]
    }
  ],
  "corrections": []
}
```

`applies_to` 只是给人看的说明，**不会被执行器校验**；真正拦截的是你在写操作前主动调用 `gate`。

### 4.3 写第一条任务

`state/QUEUE.jsonl` 每行一个 JSON：

```json
{"id":"q-0001","action":"扫描 notes/ 生成 index.md 初稿","accept":"index.md 存在且条目数=30","status":"pending","par":0}
```

`par:1` 表示可并行派给子 Agent（只读任务适合并行，写操作不要并行）。

### 4.4 跑起来

```powershell
pwsh ./fde.ps1 status
# QUEUE: pending=1 done=0 | DEADENDS=0
# NEXT: [q-0001] 扫描 notes/ 生成 index.md 初稿

pwsh ./fde.ps1 resume
# === NEXT ACTION (唯一) ===
# [q-0001] ...
# 成功判据: index.md 存在且条目数=30
# === NOW.md 下一个动作段 ===
# ...
# === 禁止动作（DEADENDS，试之前先看） ===

pwsh ./fde.ps1 gate -k count_ok -v 30
# GATE PASS: count_ok (value >= 30 , value=30)

pwsh ./fde.ps1 commit -i q-0001 -e "index.md 生成，grep -c '^- ' = 30"
# COMMITTED: q-0001 | evidence=...

pwsh ./fde.ps1 tick
# RUN: CONTINUE | 剩余 300 分钟到 2026-01-01 18:00 | 禁止输出纯文本收工
# PENDING: 0 | 并行可派: 0 | 距上次落盘: 0 分钟
# ACTION: QUEUE 无 pending，立即补一条新任务...
```

`commit` 会把该行状态改为 `done`、写入 `DONE.jsonl`，并在 `NOW.md` 末尾追加一行完成记录。

没有 pending 但还没到点，`loop` 返回 `IDLE`（退出码 4）：必须补任务，不许空转。

## 5. 状态文件与字段

### NOW.md

| 段 | 作用 |
|---|---|
| `## 目标` | 一句话终点，带可量化验收数字 |
| `## RUN UNTIL: ...` | 到点才允许收工 |
| `## 当前终态` | 最近一次回读的数字与未完成项构成 |
| `## 下一个动作` | 只准写 1 条，带命令与判据；`resume` 会原样打印这一段 |
| `## 已知死路` | 人读的死路清单；机器读的是 `DEADENDS.jsonl` |
| `## 新知识` | 这次踩到、下次能省时间的结论 |

建议硬上限 80 行。上下文被压缩后，先读它，不读记忆。

### QUEUE.jsonl

| 字段 | 说明 |
|---|---|
| `id` | 唯一 ID，`commit -i` 用它定位 |
| `action` | 一条可执行动作，带命令 |
| `accept` | 成功判据，可回读验证 |
| `status` | `pending` / `done`（由 `commit` 改写） |
| `par` | `1` = 可并行派子 Agent |
| `evidence` / `finished` | `commit` 成功后自动补上 |

每次 `commit` 会重写整个文件（压缩成每行一个 JSON）。不要在里面写注释；非法 JSON 行在读取时被静默跳过，重写时会丢失。

### DONE.jsonl

成功：`{id, project, type:"action", date, queue_id, evidence}`
受阻：`{id, project, type:"block", date, reason, next}`

### DEADENDS.jsonl

`{id, project, path, why, date, retry_forbidden:true}`；`resume` 会把 `retry_forbidden` 的路径列进「禁止动作」。

### CONSTRAINTS.json

| 字段 | 说明 |
|---|---|
| `facts[]` | 已确认、不许再问用户的事实；`askable:false` |
| `gates[]` | 闸门：`id` / `expr` / `on_fail` / `applies_to` |
| `corrections[]` | 用户每次纠偏的记录：原话 → 变成哪条断言 |

### AGENTS.json

`agents[]` 每项：`id` / `name` / `stage` / `endpoint` / `acceptance` / `runs_in` / `progress_column` / `state_file`。一个有终点的项目 = 一个 Agent = 一个验收数字。

### 运行时文件

`LOCK.json`（单写者锁）、`BEAT.jsonl`（`tick`/`run` 心跳）、`heartbeat.json`（守夜墙钟心跳）、`STALL.log`（断流记录）、`NEEDS_WAKE.txt`（叫醒指令）、`watchdog.lock`（守夜单实例）。全部在 `.gitignore` 里。

## 6. 命令参考

| 命令 | 作用 | 关键参数 | 副作用 | 退出码 |
|---|---|---|---|---|
| `resume` | 唯一动作 + 成功判据 + 禁止动作 | — | 无 | 0 |
| `status` | 队列计数与下一条 | — | 无 | 0 |
| `gate` | 写前闸门 | `-k <id> -v <值>` | 无 | 0 过 / 1 不过 / 2 未定义 |
| `commit` | 标记完成并留证据 | `-i <id> -e <证据>` | 改 QUEUE、追加 DONE、追加 NOW | 0 / 2 |
| `block` | 记录阻塞与下一步 | `-r <原因> -n <下一步>` | 追加 DONE、追加 NOW | 0 / 2 |
| `deadend` | 登记死路 | `-p <路径> -w <原因>` | 追加 DEADENDS、追加 NOW | 0 / 2 |
| `tick` | 收工判定 + 心跳 + 拉起守夜 | — | 写 BEAT、拉起 watchdog | 0 继续 / 1 收工 |
| `loop` | 长跑闸门（只读） | — | 无 | 0 继续 / 1 收工 / 4 空转 |
| `run` | 长跑闸门 + 心跳 | — | 写 BEAT、拉起 watchdog | 0 运行 / 1 到点 / 3 无 RUN UNTIL |
| `acquire` | 拿单写者锁 | `-i <owner> -n <分钟>` | 写 LOCK | 0 / 5 被占用 |
| `release` | 释放锁 | `-i <owner>` | 删 LOCK | 0 / 5 非持有者 |
| `lock` | 查看锁 | — | 无 | 0 |
| `agent` | 项目 Agent 进场卡 | `-n <项目 id>` | 无 | 0 / 1 |
| `spawn` | 生成子 Agent 任务书 | `-p <项目> -i "<标题>"` | 无 | 0 |

### 6.1 gate 支持的条件

只支持这 5 种写法（`expr` 整行匹配）：

| 写法 | 通过条件 |
|---|---|
| `value >= 100` | 数值 ≥ 100 |
| `value <= 100` | 数值 ≤ 100 |
| `value > 100` | 数值 > 100 |
| `value == true` | 值为 `true` / `True` / `1` |
| `value == false` | 值为 `false` / `0` |

没有 `<`、`!=`、区间、AND/OR。复杂规则在调用方算好，再把布尔结果传进来；或改 `fde.ps1` 的 `switch`。数字闸门收到非数字 = FAIL。

### 6.2 退出码怎么用

自动化只看退出码：`tick` 为 0 继续、1 收工；`loop` 为 0 继续、1 收工、4 必须补任务；`gate` 非 0 一律不写；`acquire` 为 5 立即退出本轮，不要打断持锁者。

## 7. 交给 Agent 的系统提示

把下面这段放进 Agent 的系统提示（替换 `<repo>`）：

```text
你在一个 file-backed 状态机里工作，仓库根目录是 <repo>。

1. 每轮开始先跑 `pwsh ./fde.ps1 resume`，只做它给出的那一个动作。
2. 写任何外部系统前先跑 `pwsh ./fde.ps1 gate -k <闸门> -v <值>`；GATE FAIL 一律不执行。
3. 每个动作结束必须落盘：成功 `commit -i <id> -e "<证据>"`；受阻 `block -r "<原因>" -n "<下一个可执行动作>"`。
4. 试过并失败的路径立刻 `deadend -p "<路径>" -w "<原因>"`，之后不得重试。
5. 每轮收尾前跑 `pwsh ./fde.ps1 tick`。返回 RUN: CONTINUE 就继续做；只有 RUN: STOP 才允许汇总。
6. 你的回复不能以纯文本结束——最后一步必须是工具调用。
7. 只有三类事可以打断用户：登录失效/验证码、不可逆删除需授权、平台规则结论缺官方出处。
```

上下文被压缩后，先读 `state/NOW.md` 和 `state/DEADENDS.jsonl`，不要凭记忆复述进度。

## 8. 长跑与守夜

- `tick` 与 `run` 会写 `state/BEAT.jsonl`，并尝试拉起 `fde_watchdog.ps1`（独立进程）。
- `tick` 是收工判定；`run` 是长跑闸门（无 `RUN UNTIL` 时退出码 3）。
- `fde_runner.ps1` 是可选的外部守夜，前台循环，建议单独开终端或做成计划任务：

```powershell
pwsh ./fde_runner.ps1 -Until "2026-01-01 18:00" -StallMinutes 10
```

它每 60 秒写 `state/heartbeat.json`；`idle_minutes >= StallMinutes` 时追加 `state/STALL.log`。

`fde_watchdog.ps1` 更完整：同时看 `BEAT.jsonl`、`DONE.jsonl`、`QUEUE.jsonl`，断流时写 `STALL.log` 和 `NEEDS_WAKE.txt`（含下一个动作），到点自动退出，并用 `watchdog.lock` 保证单实例。

怎么读证据：

- `heartbeat.json` 的 `ts` 是墙钟最后存活时间。
- `STALL.log` 每行是一段被浪费的时间。
- `NEEDS_WAKE.txt` 是叫醒后可直接接上的动作。

守夜不替你干活，也不会重启 Agent；它只留下证据和叫醒指令。

## 9. 多项目与子 Agent

`state/AGENTS.json` 定义项目：

```json
{
  "agents": [
    {
      "id": "docs",
      "name": "文档索引",
      "stage": "扫描 → 生成 → 校验",
      "endpoint": "index.md 条目数 = 30",
      "acceptance": "30/30",
      "runs_in": "background",
      "progress_column": "C",
      "state_file": "state/agents/docs.now.md"
    }
  ]
}
```

- 项目 Agent 进场先跑 `pwsh ./fde.ps1 agent -n docs`，拿到身份、8 条硬规则、锁状态、`RUN UNTIL`、pending 和唯一动作。
- 派子 Agent：`pwsh ./fde.ps1 spawn -p docs -i "回读 index.md 条目数"`，输出可直接作为 `create_agent` 的 title 与 hint（`agent_type` 按你的 runtime 调整）。
- 子 Agent 短命：只做一个阶段，结果只回给项目 Agent，不向上汇报过程。

调度台（主 Agent）只做三件事：优先级、抢资源裁决、按固定时间汇总验收数字。项目之间不直连。

## 10. 接进任意 Agent runtime

最小契约四步：

1. 会话开始（尤其上下文被压缩后）：读 `state/NOW.md`。
2. 每轮：`resume` → 做那一个动作 → `gate`（如需写）→ `commit` / `block`。
3. 收尾：`tick`；退出码 0 继续，1 收工。
4. 开始长跑前：`acquire -i <run-id> -n <分钟>`；结束 `release -i <run-id>`。

伪代码：

```powershell
pwsh ./fde.ps1 acquire -i run-001 -n 90
while ($true) {
  pwsh ./fde.ps1 tick
  if ($LASTEXITCODE -eq 1) { break }
  pwsh ./fde.ps1 resume
  # 执行 resume 给出的唯一动作
  # 成功：commit；受阻：block
}
pwsh ./fde.ps1 release -i run-001
```

`fde.ps1` 用脚本自身位置定位 `state/`，从哪个目录调用都行；但 `NOW.md` 里的命令建议统一写成仓库根目录相对路径。

## 11. 浏览器与平台适配器（可选）

`open_store.ps1` 按配置拉起带独立 CDP 端口的 Chrome：

```powershell
pwsh ./open_store.ps1 -Store 1
```

`config/stores.local.json`：

```json
{
  "chrome_path": "C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe",
  "stores": [
    {
      "id": "1",
      "name": "店 A",
      "port": 9222,
      "profile": "C:\\cdp-a",
      "url": "https://example.com/"
    }
  ]
}
```

要点：

- 每个店独立 `user-data-dir` + 独立端口，登录态互不覆盖。
- 端口冷启动要 8–12 秒，脚本最多等 20 秒。
- 平台 API 封装、Cookie、选择器都属于业务侧，**不要放进这个仓库**。

## 12. 排障

| 症状 | 原因 | 处理 |
|---|---|---|
| `tick` 立刻 `RUN: STOP` | `NOW.md` 没有 `RUN UNTIL` 或格式不对 | 写成 `## RUN UNTIL: 2026-01-01 18:00` |
| `GATE FAIL: 未定义闸门` | `CONSTRAINTS.json` 里没有这个 id | 检查拼写；先跑 `init.ps1` |
| `commit: QUEUE 里没有 q-xxxx` | id 不匹配，或队列被改写 | `status` 看真实 id；不要手改 `status` 字段 |
| `LOCKED by ...` | 另一个 run 持有锁 | 等 TTL 到期，或让持有者 `release`；不要删 `LOCK.json` 硬闯 |
| `IDLE`（退出码 4） | 没有 pending 但没到点 | 补一条任务，不许空转 |
| `WARN: 10 分钟无 commit/block` | 空转 | 立刻做一个动作并落盘 |
| 中文乱码 | 文件不是 UTF-8 | 统一 UTF-8（无 BOM 也可） |
| 路径含空格报错 | 未加引号 | 用双引号包住路径 |

其它：

- `commit` 会重写 `QUEUE.jsonl`；不要在里面写注释。
- 读取时会静默跳过坏的 JSONL 行；数量对不上时先检查 JSON 是否合法。
- `acquire` 默认 TTL 60 分钟；到期自动失效，防止死锁。
- `commit` / `block` / `deadend` 写入的 `project` 字段固定为 `fde`；多项目时在证据文本里标注项目，或改脚本。

## 13. 安全与发布

发布前必跑：

```powershell
pwsh ./tools/prepublish-scan.ps1
```

命中任意一条即退出码 1。它扫描：店号/项目号、店铺码、广告账户、仓库号、法体号、邮箱、中国手机号、Windows 用户路径、平台商品链接、OpenAI/GitHub/AWS 密钥、私钥块，以及 `Cookies`、`Login Data`、`heartbeat.json`、`LOCK.json` 等文件名。

绝对不要提交：

- `**/.chrome_profile/`、`Cookies`、`Login Data`、`Web Data`、`Local State`
- `*.env`、`*.local.json`、`config/stores.local.json`
- `state/` 下的真实运行文件（`NOW.md`、`QUEUE.jsonl`、`DONE.jsonl`、`LOCK.json` 等）
- 任何后台截图、订单导出、供应商报价

## 14. 已知限制

- `gate` 只支持 5 种表达式（见 6.1），不支持区间和逻辑组合。
- 锁是协作式的文件锁，不是操作系统级互斥；所有入口必须自觉 `acquire`。
- 自动拉起守夜依赖 Windows 的 `Win32_Process`；Linux/macOS 会走 `Start-Process` 回退，建议显式起 `fde_runner.ps1`。
- 不重试、不做业务判断、不管理凭据；失败就是 `block` + 下一个动作。
- 状态文件是纯文本，适合单机；多机共享需要自己加锁或换存储。

## 15. 文件地图

```text
fde.ps1                    状态机（14 条命令）
fde_runner.ps1             墙钟守夜（可选）
fde_watchdog.ps1           独立守夜（tick/run 自动拉起）
open_store.ps1             按配置拉起带 CDP 的 Chrome（可选）
config/stores.example.json
state/*.example.*          模板
docs/LOOP_CONTRACT.md      为什么 Agent 会自己停
docs/ARCHITECTURE.md       状态图、轮次生命周期、失败模式
docs/USAGE.md              本文
tools/init.ps1             模板落地
tools/prepublish-scan.ps1  发布前扫描
```

---

版本：v0.1.0 · MIT
