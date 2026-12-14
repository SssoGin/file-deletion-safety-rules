# 文件安全删除规则

[English](README.md) | **简体中文**

**1.3.2** 适用于 Windows 上的 Codex、Claude Code、OpenCode、DeepSeek Harness、Antigravity 和 Qoder 国际版。

**普通清理默认送入回收站（模式 B）。** 只有明确要求隔离才使用模式 A。回收前会检查最长原路径和预计回收路径，超限时保留原件。

## 先看状态，再决定改什么

在源码包根目录打开 PowerShell 7。运行下列命令只读检查六个客户端、共享文件和安装回执。

```powershell
.\safety.ps1
```

| 想做的事 | 命令 |
|---|---|
| 只看 Antigravity 的规则和下一步 | `.\safety.ps1 Status -Tool Antigravity` |
| 预览安装或升级 Antigravity | `.\safety.ps1 Install -Tool Antigravity` |
| 预览添加 Qoder 国际版 | `.\safety.ps1 Install -Tool Qoder` |
| 校验 Qoder 国际版 | `.\safety.ps1 Verify -Tool Qoder` |
| 只选两个客户端 | `.\safety.ps1 Install -Tool 'Codex,Claude'` |
| 预览安装或升级全部六端 | `.\safety.ps1 Install -Tool All` |
| 严格校验指定客户端与当前包 | `.\safety.ps1 Verify -Tool Antigravity` |
| 预览只卸载 Codex 规则 | `.\safety.ps1 Uninstall -Tool Codex` |
| 预览卸载全部并备份移出共享文件 | `.\safety.ps1 Uninstall -Tool All -RemoveSharedFiles` |
| 给脚本读取状态 | `.\safety.ps1 Status -Json` |

**上表没有写入操作。** 安装或卸载前，核对预览中的文件、受影响客户端、规则块和备份目录。确认后，在同一目录运行预览末尾带 `-Apply` 和完整 `PlanSha256` 的命令。重复安装没有变化时，无需执行。写入完成后用相同的 `-Tool` 验证安装，新开会话加载规则。

- 工具名忽略大小写，支持逗号分隔。`All` 必须单独使用。新入口对安装和卸载要求明确选择工具。`Verify` 不指定工具时要求六端全部安装，部分安装请指定工具或用 `Status`。
- `-UserProfileRoot` 可指定现有本地固定卷上的独立用户目录。预览和执行必须使用相同目录。`-Language zh-CN` 或 `-Language en` 切换终端语言。`-Json` 输出机器可读结果。
- 六端共享一份策略和两个独立工具。升级其中一端可能更新其他已装工具使用的共享文件，预览会列出最终的工具集合。默认卸载保留共享文件。只有最后一个规则块也将移除且所有权校验通过时，`-RemoveSharedFiles` 才能将共享文件移入事务备份。
- 本包不会修改账号、凭据、客户端设置或服务。安装不代表模型一定遵守规则，也不保证当前环境可自动使用回收站。

### 六端入口与个人规则

| 工具值 | 相对用户目录的文件 |
|---|---|
| `Codex` | `.codex/AGENTS.md` |
| `Claude` | `.claude/CLAUDE.md` |
| `OpenCode` | `.config/opencode/AGENTS.md` |
| `DeepSeekHarness` | `.dsh/AGENTS.md` |
| `Antigravity` | `.gemini/GEMINI.md` |
| `Qoder`（国际版） | `.qoder/AGENTS.md` |

`Qoder` 使用国际版默认[用户级静态指令文件](https://docs.qoder.com/cli/memory)。`-Tool All` 从 1.3.0 起包含 Qoder。只升级原五端时，请使用 `-Tool 'Codex,Claude,OpenCode,DeepSeekHarness,Antigravity'`。不会写入 `.qoder-cn`、项目规则或客户端设置。`-UserProfileRoot` 也会拒绝国内版目录 `.qoder-cn` 和 `com.qodercn.app.stable` 及其子目录。若自定义过配置目录或 `context.fileName`，请先确认客户端会读取默认文件。文件校验不证明某次对话已加载规则。

本包管理 `FILE-DELETION-SAFETY-RULES` 区块。个人规则模板独立管理 `PERSONAL-AGENT-RULES`，两者可以按任意顺序安装。状态中的“个人规则”只表示检测到区块标记，不校验其正文、来源或加载情况。请确认两个工具使用同一个配置入口，尤其是自定义客户端目录或已有 override 文件的环境。安装器拒绝把删除规则嵌入个人规则或 MALTS 区块。

Antigravity 使用 `~/.gemini/GEMINI.md`，参见[规则文档](https://antigravity.google/docs/rules/)。若 Gemini CLI 也读取该文件，会看到同一规则。安装预览按合并后文件检查 24,000 字节上限，超出时整批停止，绝不截断原文。保留原有正文、UTF-8 BOM 状态和换行。

## 日常使用

| 请求 | 处理方式 | 恢复与空间 |
|---|---|---|
| 删除、清理、移除 | B（默认），检查身份、容量和路径后请求送入当前用户回收站 | 核验恢复证据后才算成功，不释放空间 |
| 明确要求隔离 | A，同卷移到 `.deletion-quarantine` 批次目录 | 可恢复，不释放空间 |
| 永久删除、彻底删除、清理空间 | C，先展示精确范围和不可恢复影响，取得相应确认 | 不进回收站，Agent 无法恢复 |

新会话默认开启。可以直接说「查询文件安全删除规则状态」「关闭文件安全删除规则」「启用文件安全删除规则」。只有直接、明确的命令才切换。问句、引用、否定和含义不清的表达不切换。关闭只对当前会话中尚未开始的操作有效，不落盘，不跨客户端。新会话、切换 Agent 或恢复后状态不明确时默认开启。其他权限和项目要求仍有效。

### 在一个入口查找、核验和恢复隔离项

可以直接对 Agent 说「列出所有隔离批次」「核对 D 盘上次隔离的内容」或「只预览恢复该批第 2 项」。新隔离统一放到原盘根部的 `.deletion-quarantine`。同一批来自不同目录的同名文件保留编号，如 `0001__old.log` 和 `0002__old.log`。每批一份私有 `manifest.json` 记录原位置、统计和内容指纹。不会在项目里新建隔离目录，也不会自动查找或搬迁旧隔离区。

以下命令只读，需要 Windows 上的 PowerShell 7.2 或更高版本。将示例盘符、批次号和路径换成实际值。

```powershell
$q = Join-Path $HOME '.agents\Quarantine.ps1'
& $q
& $q List -Drive D -Json
& $q Inspect -Drive D -BatchId 20260805T130000Z-a1b2c3d4 -Json
& $q Restore -Drive D -BatchId 20260805T130000Z-a1b2c3d4 -Index 2 -Json
& $q Isolate -LiteralPath 'D:\Build\old.log','D:\Logs\old.log' -ProtectedRoot 'D:\Build' -Json
```

| 想做什么 | 需要知道的事 |
|---|---|
| 查看批次 | 默认汇总固定盘。大小取自清单。`PRESENT` 表示各项都在，`PARTIAL` 表示部分在位，`RECORD_ONLY` 表示只剩记录。用 `Inspect` 核验实际内容，缺项不能当作已恢复 |
| 确认后执行 | 核对第 2 节清理确认卡或恢复清单。沿用同一组参数，提供预览的 `-BatchId` 和 `-Apply <PlanSha256>`。恢复时已有批次号，无须重复传参。省略 `-Index` 会选择整批 |
| 检查结果 | 退出码 0 且返回 `QUARANTINED_VERIFIED` 或 `RESTORED_VERIFIED` 才算对应操作成功。失败后先按编号核对原处和隔离区，不重跑整批 |
| 处理例外 | 每次移动限一个本地固定 NTFS 卷。不同盘可共用批次号。只有已逐个确认的目录内部 Junction 才用 `-AllowInternalJunction`。绝对链接在隔离时可能暂时失效。拒绝覆盖、跨卷复制、未知权限和越界链接 |

若已确认的完整目录含旧隔离区，默认停止。只有逐个核对旧区用途、备份和恢复位置后，才能在确认卡中单列范围，传入 `-ReviewedNestedQuarantine` 的精确绝对路径数组。遗漏、多报、父目录替代或直接选中隔离区都会被拒绝。`Inspect` 分别报告隔离内容的 `State` 和恢复位置的 `OriginState`，`BLOCKED` 表示原位置已占用或无法安全使用。

隔离不释放空间。清单含原始路径，请勿分享或提交。恢复后保留清单用于核对，工具没有自动过期、清空或永久删除入口。清理旧批次或剩余记录需单独核对授权。

### 清理确认

统一使用固定十行、两列 Markdown 表格作为清理确认卡。以下是同目录 200 个连续编号文件的**示意**，不代表任何实际授权或环境检查结果。

| 项目 | 内容 |
|---|---|
| 清理对象 | 本轮构建的临时日志 |
| 位置 | `D:\Build\Logs` 下 `run-0001.log` 至 `run-0200.log`，连续 200 项 |
| 清理范围 | 仅本次快照中的 200 个直属文件，保留父目录 |
| 内容 | 200 个文件，0 个目录 |
| 占用空间 | 204,800 字节（200 KiB），不释放空间 |
| 清理原因 | 构建已结束，日志可重建 |
| 清理方式 | 模式 B，移入当前用户回收站，可恢复，不清空回收站 |
| 安全边界 | 保留其他文件和子目录。实际操作须核对链接、保护范围、Git 状态、身份、容量和兼容性 |
| 清理结果 | 预计仅上述日志从原位置消失 |
| 恢复方式 | 用户从回收站还原 |

同一绝对目录只写一次。离散项列相对名称，编号有缺口就分段。可恢复操作中，已核对完整同级清单时可用“本批全部直属项，保留……”描述。对于混合目录，脚本也会比较“本批全部 `.tmp` 直属项，保留 `active.tmp`”这类写法，选择更短的等价表述。同扩展名的目录、隐藏项和大小写变化也计入核对。仅处理子项时，不能把父目录本身当成目标。永久删除只接受能逐项还原的精确范围。实际执行仍逐一绑定完整路径和元数据指纹，不能执行通配符或重新搜索后扩大范围。成功结果按组汇总，失败、跳过和残留精确说明。

可按需保存机器快照辅助核对与恢复。快照不自动产生授权。`scripts/Format-CleanupLocation.ps1` 可选地从已核对的路径数组生成 `位置` 单元格。它不读取目标、不扫描目录，也不执行清理。

```powershell
# $reviewedPaths 来自已核对的顶层目标快照
$reviewedPaths | .\scripts\Format-CleanupLocation.ps1
# 仅限可恢复模式，并须已核实包含隐藏项的完整同级清单
.\scripts\Format-CleanupLocation.ps1 -LiteralPath $reviewedPaths -Mode RecycleBin -SiblingInventory $allSiblings
```

每个 Junction 都要解析。仅处理入口时保留共享真实目标，另选的真实目标在顶层目录之外须独立列出，已被覆盖的目标不重复统计。用途不明时停止。模式 B 遇到 Junction 或其他 reparse point 不可用。

已授权、可恢复的常规编辑无需额外确认。临时文件永久删除例外须由用户明确授权，安装或读取本包不自动产生该授权。仅覆盖[完整策略](policy/file-deletion-safety.md)第 0 节满足全部条件的临时文件，仍展示十行表。非空目录、用户资料、代码、交付物、凭据及必要恢复材料不在例外内。

### 当前用户 Temp 与回收站检查

`AppData\Local` 受保护。明确清理当前用户的 `AppData\Local\Temp` 子项时，先核实来源、使用状态、排除项和授权，逐个子项使用 `-AllowUserTemp`。**Temp 根目录始终保留**。不放行其他用户、相邻应用数据、系统 Temp、链接、受保护内容或正在使用的文件。不能仅凭位置或扩展名推定可删。参数不依赖 `TEMP` 或 `TMP` 环境变量，也不赋予永久删除权限。

下列只读操作由 Agent 在核对同目录 helper 和策略内固定哈希后，用独立子进程调用。实际使用必须同时核对退出码、stderr 和 JSON，详见策略第 4 节。

| 参数 | 成功状态 | 做了什么 |
|---|---|---|
| `-CheckSession` | `SESSION_VERIFIED` | 只核对 Windows 交互会话、Explorer 和当前用户，不读目标 |
| `-InspectOnly -LiteralPath <单个文件或目录>` | `INSPECTED` | 读取目标数量、字节、指纹和卷容量，不核对授权 |
| `-ValidateOnly` 加预期类型、数量、字节和保护根 | `VALIDATED` | 核对快照及环境，返回要绑定的元数据指纹 |

检查和验证结果的 `Evidence` 会给出最长原路径 `SourcePathChars` 和预计回收路径 `ProjectedRecyclePathChars`。二者均按 UTF-16 代码单元统计，包含空目录在内的所有后代。脚本按 [Windows 传统路径长度限制](https://learn.microsoft.com/en-us/windows/win32/fileio/maximum-file-path-limitation) 保守预检，给结尾空字符留一位，最多接受 259。短路径通过预检仍须验证实际回收结果。

处理用户 Temp 子项时，检查、验证和执行须对同一路径使用同一 `-AllowUserTemp` 范围，并核对 `Evidence.UserTempScope`。真实执行还要有确认卡、相应授权、同卷兼容性验证和完整指纹。只有 `RECYCLED_VERIFIED` 及恢复证据齐全才算回收成功。helper 哈希改变后应重新验证同卷兼容性。元数据指纹不等同于文件内容哈希。

### 失败时怎么办

| 结果 | 处理 |
|---|---|
| `NOT_INSTALLED` / `SHARED_ONLY` | 尚未安装客户端规则，或仅保留共享文件 |
| `UPGRADE_AVAILABLE` / `LEGACY_MIGRATION` | 检查已装版本，先预览安装，旧规则块应一并选择 |
| `RECEIPT_NOT_CANONICAL` | 工具集合正确但回执格式或顺序不符，核对重新安装预览 |
| `ATTENTION` / `FAILED` | 先检查标记、回执、共享文件、编码或链接。保留用户改动 |
| `PLAN_REQUIRED` / `PLAN_MISMATCH` | 没写入文件。核对新预览，不复用旧哈希 |
| `ROLLED_BACK` / `ROLLBACK_FAILED` | 查看 `BackupRoot`、错误及未恢复路径。外部改写不会被强制回滚 |
| `PROTECTED_TARGET` / `TEMP_SCOPE_MISMATCH` | 检查是否选中了目录根、受保护路径或超出当前用户 Temp 的目标 |
| `NON_INTERACTIVE_SESSION` / `EXPLORER_NOT_FOUND` / `SESSION_MISMATCH` / `IDENTITY_MISMATCH` / `IDENTITY_UNVERIFIABLE` | 当前 Agent 运行环境不支持自动回收站，没有移动任何文件。用户可手动回收或明确选择隔离 |
| `TEMP_ITEM_UNAVAILABLE` | 临时文件被占用或无法访问。保留该项，不强制关闭程序。独占只读检查成功也不能替代用途判断 |
| `RECYCLE_PATH_TOO_LONG` | 任一长度达到 260。保留原件，报告两项长度，不自动隔离或永久删除 |
| `SAFETY_INCIDENT` | 原目标消失但恢复证据不足，立即停止后续清理并核查恢复手段 |

## 获取与脚本兼容性

```powershell
git clone https://github.com/SssoGin/file-deletion-safety-rules.git
Set-Location .\file-deletion-safety-rules
```

也可解压完整源码 ZIP。保留 `safety.ps1`、`scripts/lib`、原入口、适配器、策略、两个工具脚本和 `manifest.json` 的相对位置。以包内 `manifest.json` 确认版本。

已有自动化仍可使用 `scripts/Install-FileDeletionSafetyRules.ps1`、`scripts/Verify-FileDeletionSafetyRules.ps1` 和 `scripts/Uninstall-FileDeletionSafetyRules.ps1`。这三个入口默认工具仍为 `All`，输出 JSON。安装与卸载默认 `-Mode Preview`，明确确认后使用 `-Mode Apply -ExpectedPlanSha256 <已审阅哈希>`。新入口以 `-Apply <已审阅哈希>` 表达同一操作。两种入口可交叉使用同一版的同一计划。管理脚本退出码 0 表示调用成功，1 表示错误，2 表示计划被拒绝或事务已回滚，3 表示回滚未完整恢复。

### 所有权与恢复

- `.agents/file-deletion-safety-rules.install.json` 绑定版本、共享文件哈希和工具集合。严格验证会重建规则块与回执。未选择的客户端也参与所有权核对。安装与卸载复用同一套文件快照、计划哈希、并发检查和回滚流程。
- 仅识别已知的旧版策略与 helper 组合。v1.0.0 无回执迁移须有精确共享文件与对应规则块。v1.0.1 历史模板按固定哈希识别。发现不受支持的未托管删除安全规则、混合标记、缺失文件、未知旧版或用户改写时停止。先保留完整原件并人工核对，不能强制接管。
- 每次有变更的事务在用户目录的 `.file-deletion-safety-rules-backups` 下保存 `plan.json` 和恢复文件。用操作 `Index` 对应 `before-0000.bin` 或 `removed-0000-原名称`。失败时反向恢复，拒绝用已变化的备份覆盖文件。备份可能含私人配置，请勿提交或分享。无变更不创建备份。

## 维护入口

| 要调整的行为 | 从这里看 |
|---|---|
| 命令参数与可读输出 | `safety.ps1`、`scripts/lib/Console.ps1` |
| 客户端清单、包完整性与路径 | `Package.ps1`、`Files.ps1` |
| 规则块、编码、回执与旧版迁移 | `Profile.ps1`、`Receipt.ps1` |
| 预览范围、写入、备份与回滚 | `Plan.ps1`、`Transaction.ps1` |
| 状态与严格验证的 JSON 结果 | `Commands.ps1` |
| 清理确认卡和实际回收限制 | `policy/file-deletion-safety.md`、`helpers/Recycle-Bin-Only.ps1` |
| 集中隔离、批次查询和按编号恢复 | `helpers/Quarantine.ps1`、`tests/Test-Quarantine.ps1` |

共享脚本位于 `scripts/lib`。安装、卸载和验证的旧入口只负责转发参数。两个工具脚本独立运行，不加载这些共享脚本。更改 helper 时，先核对行为，再同步策略与版本说明里的 helper 哈希，最后更新 `manifest.json` 的运行时摘要。

## 本地测试

```powershell
pwsh -NoProfile -File .\tests\Test-Package.ps1
```

默认使用 `.test-profile`，可通过 `-FixtureParent` 指定单独的测试位置。测试包含 PowerShell 7 行为检查和 Windows PowerShell 5.1 语法解析，不向真实回收站发送文件，不永久删除测试目录。`manifest.json` 校验运行时文件的内部一致性，不能证明发布来源。请另行核对可信提交或标签。

[双语版本说明](RELEASE_NOTES.md) · [GitHub Releases](https://github.com/SssoGin/file-deletion-safety-rules/releases) · [MIT 许可证](LICENSE)
