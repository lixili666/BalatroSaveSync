# 小丑牌存档同步（Balatro Save Sync）

[![Version](https://img.shields.io/badge/version-0.5.1-blue.svg)](#版本记录)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

一个用于 **Balatro（小丑牌）** 的 Steamodded 模组：通过你自己的**私有 GitHub 仓库**，在 Windows / macOS / Linux 电脑和带 Steamodded 的 iOS 重打包版之间同步当前存档槽以及 `comfort-run-history` 历史文件。

> **English:** A Steamodded mod for Balatro that syncs the current save slot and `comfort-run-history` across devices through a private GitHub repository that you own. The UI is Chinese. This repository contains the mod source and documentation only; the private repository used for save data is created by each user.

本仓库只包含**模组源码和说明**。同步使用的私有数据仓库需要你自己创建（见[配置 GitHub](#配置-github)），不要把那个仓库公开，也不要把访问令牌提交到 Git 仓库。

首次使用前请先手动备份存档。本项目是第三方模组，与 LocalThunk、Playstack 无关联。

## 功能特性

- 同步当前存档槽（`G.SETTINGS.profile`）的 `profile.jkr`、`meta.jkr`、`save.jkr`。
- 同步整个 `comfort-run-history/` 文件夹（递归同步所有子目录和文件）。
- **按文件增量传输**：只上传/下载新增或内容变化的文件，槽位文件和 comfort 文件都是如此。
- **单次提交上传**：一次同步的多个变化通过 GitHub GraphQL `createCommitOnBranch` 合并为一个提交。
- **并发保护**：上传固定基于读取到的分支提交（`expectedHeadOid`），云端被其他设备更新时拒绝覆盖，而不是丢失修改。
- **Windows 异步网络**：使用 `SMODS.https.asyncRequest`，等待网络时不阻塞游戏界面；Windows 下载把本轮所有变化的文件放进同一个并行请求批次。
- **无变化快速路径**：本机已与云端一致时，下载直接提示“已是最新”，不创建备份、不锁定写入、不要求重启。
- **下载前自动备份**，保留数量可配置；写入后重新校验，失败时自动回滚。
- iOS 使用模组自带的 LuaJIT FFI / Foundation 网络桥接，在独立工作线程中执行 HTTPS 请求。
- 主菜单直接显示状态与按钮：iOS 显示 **上传 / 下载 / 退出**，PC 显示 **上传 / 下载**（退出使用官方主菜单按钮）。
- 游戏内配置导入：支持完整配置文本、JSON、只复制新 token、或只复制 `backup_limit` 一行。

## 支持平台

- **Windows / macOS / Linux**：需要 [Steamodded](https://github.com/Steamodded/smods) 和正常运行的游戏。Windows 使用 `SMODS.https.asyncRequest`；如果 `SMODS.https` 缺失，会回退到 Balatro 自带的 `https` 模块。
- **iOS**：需要带 Steamodded 的 Balatro 重打包版，并启用“文件共享”。官方 App Store 版和官方 Google Play 版不能加载模组。
- 同步只使用 GitHub API：读取和下载使用 Contents API，上传使用 GraphQL `createCommitOnBranch`。不支持 WebDAV、OneDrive、Google Drive 或自建同步服务端。

## 同步范围

当前存档槽的三个文件：

```text
<存档目录>/<槽位>/
  profile.jkr
  meta.jkr
  save.jkr
```

以及整个 `comfort-run-history/` 文件夹：

```text
<存档目录>/comfort-run-history/
  p1/
    index.lua
    runs/
      1.lua
      ...
```

- 会同步 `comfort-run-history` 下所有子目录和文件，不只是当前档位的 `p1`。
- 不包含 `settings.jkr`（分辨率、音量等设备设置本来就应该不同）。
- 不包含其他模组目录和其他存档槽位。
- 槽位三个文件按整份槽位快照语义覆盖，但只传输新增或内容变化的槽位文件。
- `comfort-run-history` 不传播删除：本机独有的文件不会被下载删除，远端独有的文件也不会被上传删除，两边保留并集。同名但内容不同的文件以上传/下载的一方为准。

## 主菜单的同步按钮

| 按钮 | 作用 |
|---|---|
| 上传 | 用本机当前槽位快照覆盖云端；只上传新增或变化的槽位文件和 comfort 文件，并合并为一次 GitHub 提交；如果云端已包含本机所有内容且已是新格式，会提示无需上传；旧格式即使内容相同也会先迁移 |
| 下载 | 用云端槽位快照覆盖本机；只下载本机缺失或变化的槽位文件和 comfort 文件，本机独有的 comfort 文件会保留；本机已与云端一致时直接提示无需下载，不备份也不锁定写入；真正覆盖前自动备份本机 |
| 退出 | 仅 iOS 的模组行显示；快速退出游戏，上传或下载进行中时不会退出。PC 使用官方主菜单自带的退出按钮；同步进行中官方退出也会提示等待 |

- 主菜单上的状态文字会显示最近一次上传/下载的结果；同步按钮区域没有额外的黑色面板背景。
- 界面不提供“检测同步”和“检测连接”按钮。连接是否正常会在上传/下载时反馈；详细错误看 `save_sync/sync.log`。
- 界面不提供自动合并；**上传/下载是明确的覆盖操作**，覆盖前请确认要保留哪台设备的数据。
- iOS 不允许应用自己重启，因此用 **退出** 按钮：退出后重新点游戏图标，确保下载的存档被完整重新加载。

## 安装

### PC（Windows / macOS / Linux）

1. 确认已经安装 Steamodded。
2. 从 [Releases](https://github.com/lixili666/BalatroSaveSync/releases/latest) 下载最新的 `BalatroSaveSync-vX.Y.Z.zip` 并解压，得到 `BalatroSaveSync` 文件夹。也可以直接从本仓库复制 `BalatroSaveSync/` 文件夹。
3. 把 `BalatroSaveSync` 文件夹放到 Balatro 的 `Mods` 目录，使 `manifest.json` 位于以下位置之一：

   ```text
   Windows:  %APPDATA%\Balatro\Mods\BalatroSaveSync\manifest.json
   macOS:    ~/Library/Application Support/Balatro/Mods/BalatroSaveSync/manifest.json
   Linux:    ~/.local/share/Balatro/Mods/BalatroSaveSync/manifest.json
   ```

4. 启动游戏，回到主菜单，应出现“存档同步”状态文字和上传、下载按钮。

### iOS（重打包版 + Steamodded）

1. 准备能运行 Steamodded 的 iOS 版 Balatro，安装时启用“文件共享”。
2. 在“文件”App 中打开 Balatro 的 `game` 目录。
3. 把 `BalatroSaveSync` 文件夹复制到 `game/Mods/`，与 `smods-main` 同级，并确认存在 `BalatroSaveSync/manifest.json`。
4. 完全退出并重新启动游戏。主菜单上应出现三个按钮和状态文字。

如果看不到 `Mods` 目录，先在“文件”App 中创建它，或参考重打包工具/Steamodded 的说明确认模组目录。

设备上的路径：

```text
On My iPhone/iPad > Balatro > game > Mods > BalatroSaveSync
On My iPhone/iPad > Balatro > game > save_sync > config.json / config.txt / sync.log
On My iPhone/iPad > Balatro > game > comfort-run-history
```

## 配置 GitHub

模组需要你的一个**私有** GitHub 仓库保存同步数据，以及一个有 Contents 写权限的令牌。

1. 在 GitHub 新建一个**私有**仓库，确保默认分支叫 `main`。这个仓库只用来保存你自己的存档数据。
2. 生成一个 **fine-grained personal access token**：
   - Repository access 只选择这个私有仓库；
   - Permissions → Contents 设为 **Read and write**（Metadata 会自动包含只读权限）。
3. 配置内容格式：

   ```text
   owner=你的GitHub用户名
   repo=my-save-sync
   branch=main
   device=WindowsPC
   token=github_pat_开头的令牌
   backup_limit=10
   ```

   `branch` 和 `device` 可省略。`device` 仅用于显示和日志，不参与认证，也不参与签名。

   `backup_limit` 控制每个存档槽位最多保留多少个下载前备份，默认 `10`；设为 `0` 表示不自动清理。

### 填进模组

**方式一：游戏内导入（推荐）**

打开 **模组 → Balatro Save Sync → 配置**，复制以下任意一种内容到剪贴板，再点 **从剪贴板导入配置**：

- 完整配置文本（`owner=... repo=... branch=... device=... token=...`，可带 `backup_limit=10`）；
- 只复制一个新的 `github_pat_...` / `ghp_...` token（或 `token=...` 这一行；会保留现有 owner、repo、branch、device）；
- 只复制 `backup_limit=10` 这一行来修改备份数量（保留其余配置）；
- 复制 `config.json` 的完整 JSON 内容。

导入结果会显示在配置页和主菜单状态文字上；导入后回主菜单上传或下载即可。如果刚刚下载过存档，仍需要退出并重新启动游戏。

**方式二：手动放置文件**

把配置内容保存为：

```text
<存档目录>/save_sync/config.txt
```

游戏启动时会读取它；如果 `save_sync/config.json` 已经存在，会优先读取 `config.json`。也可以用“文件”App 直接编辑已有的 `config.json`。

不要把令牌发给别人、提交到 Git 仓库，或放进模组目录。

## 使用流程

通用规则：

- 只在**主菜单**执行上传和下载；游戏进行中会拒绝覆盖操作。
- 同一时间只在一台设备上玩；覆盖前先让另一台设备**完全退出**。
- 槽位三个文件是覆盖操作，但只传输内容变化的部分；`comfort-run-history` 按文件增量上传/下载，两边独有的 comfort 文件都不会被删除。
- 下载后模组会暂停本次运行期间的存档写入。请点主菜单的 **退出** 并重新打开游戏；仅返回主菜单或重开一局不够。
- 建议关闭 Balatro 的 Steam Cloud，以免 Steam 启动时把旧存档写回来。
- 多台设备应安装相同版本的模组和会修改存档内容的其它模组。
- 首次使用 v0.5.0 及以上版本时，所有参与同步的设备都应先升级到 v0.5.0 或更高版本，再由任意一台执行第一次上传迁移。旧版 v0.4.2 及更早版本会拒绝 `format: 4`，升级前不要混用新旧模组。

### 上传

1. 确认本机当前槽位和 `comfort-run-history` 是你要保留的版本。
2. 点 **上传**。首次上传会创建 `saves/slotN.json`（槽位号按当前档位变化）和 `saves/slots/<槽位>/` 下的槽位文件。
3. 如果云端还是旧格式（`format: 2` 或 `format: 3`），这一次上传会自动完成到 `format: 4` 的迁移，把槽位文件写入 `saves/slots/<槽位>/`，并把 `format: 2` 内嵌的 comfort 文件展开为独立文件。迁移只需一次，之后只上传变化的文件。只下载、不上传不会触发迁移。

### 下载

1. 确认云端快照是你要保留的版本。
2. 点 **下载**。模组会先备份本机，再覆盖当前槽位，并只写入本机缺失或内容不同的 comfort 历史文件；本机独有的 comfort 文件会保留。
3. 点主菜单的 **退出**，再重新打开游戏。

### 切换设备

1. A 设备完全退出游戏。
2. B 设备启动，进入主菜单。
3. 如果以 B 设备为准，点 **上传**；如果以云端为准，点 **下载**。
4. 下载后点 **退出** 并重新打开游戏。

## 备份与恢复

下载/覆盖前，模组会把当时的文件保存到：

```text
<存档目录>/save_sync/backups/<槽位>/<日期时间>/
  profile.jkr
  meta.jkr
  save.jkr       （如果当时存在）
  comfort-run-history/...
  backup.json
```

上传不会在本机产生备份；被覆盖的旧云端版本保留在 GitHub 的 Git 历史中。

### 自动清理旧备份

每个槽位默认最多保留 `10` 个备份。每次下载前新建备份后，如果该槽位的备份数量超过 `backup_limit`，模组会从最早的备份开始删除，直到不超过上限。例如 `backup_limit=5` 时，只保留最近 5 次下载前的备份。

在配置文本中写 `backup_limit=5`（或 JSON 中写 `"backup_limit": 5`），也可以只复制 `backup_limit=5` 这一行，在 **模组 → Balatro Save Sync → 配置** 里导入。设为 `0` 关闭自动清理。当前值会显示在配置页的“备份上限”一行。

恢复备份（请先完全退出游戏）：

1. 打开 `save_sync/backups/<槽位>/<日期时间>/`。
2. 把 `profile.jkr`、`meta.jkr`、`save.jkr` 复制回 `<存档目录>/<槽位>/`。
3. 把 `comfort-run-history/` 复制回 `<存档目录>/`。
4. 如果备份里没有 `save.jkr`，删除当前槽位中的 `save.jkr`，避免恢复出不属于该快照的残局。
5. 启动游戏验证。

## 日志与文件

```text
<存档目录>/save_sync/
  config.json     凭据与设备名（明文，见安全提示）
  config.txt      可选的手动配置（仅在没有 config.json 时生效）
  state.json      每个槽位的上次同步签名与远端信息
  sync.log        同步、备份、错误日志（不记录令牌）
  backups/        下载前的本机备份
```

日志超过 256 KB 会自动截断，只保留后半部分。遇到问题时查看 `sync.log` 末尾。

## 远端格式

GitHub 中每个槽位保存一个小的元数据文件、三个独立的槽位文件和若干 comfort 文件：

```text
saves/slot1.json                       # format 4 元数据（不内嵌存档内容）
saves/slots/1/profile.jkr
saves/slots/1/meta.jkr
saves/slots/1/save.jkr
saves/comfort-run-history/p1/index.lua
saves/comfort-run-history/p1/runs/1.lua
...
```

`saves/slotN.json` 是 v0.5.x 的 `format: 4` 元数据：

```json
{
  "format": 4,
  "app": "BalatroSaveSync",
  "slot": "1",
  "signature": "……",
  "saved_at": 1766200000,
  "uploaded_at": 1766200001,
  "device": "iPhone",
  "mod_version": "0.5.1",
  "hashes": {
    "profile.jkr": "……",
    "meta.jkr": "……",
    "save.jkr": "……"
  },
  "sizes": { "profile.jkr": 654084 },
  "extra_meta": {
    "comfort-run-history/p1/index.lua": {
      "sha": "……",
      "size": 18892
    }
  },
  "extra_signature": "……"
}
```

- `signature` 由槽位文件的 SHA-256 组合再哈希得到；缺少的文件用 `missing` 参与签名。
- `extra_signature` 由远端 `comfort-run-history` 所有文件的“路径 + SHA-256”排序后组合再哈希得到。
- `hashes` / `sizes` 只描述 `saves/slots/<槽位>/` 下的文件；`extra_meta` 只保存每个 comfort 文件的 SHA-256 和大小。文件内容本身不在 `saves/slotN.json` 中。
- `extra_meta` 会保留远端已有的 comfort 文件，因此上传时不会删除远端独有的历史。
- v0.5.0 及以后写入 `format: 4`，读取时兼容 `format: 1`、`format: 2` 和 `format: 3`。v0.4.2 及更早版本会拒绝 `format: 4`，升级前不要混用新旧模组。
- 上传使用 GitHub GraphQL `createCommitOnBranch`，把本次变化的元数据、槽位文件和 comfort 文件合并为一个提交；删除本机已移除的槽位文件也包含在同一个提交里。上传前会固定读取到的分支提交（`expectedHeadOid`），其他设备同时更新时会拒绝覆盖。
- 下载使用 GitHub Contents API raw 读取。`format: 4` 先读取小元数据，再只下载本机缺失或哈希不同的槽位文件和 comfort 文件；每个文件校验 SHA-256 和大小，最后重新计算槽位和扩展签名。校验不通过不会覆盖本机。Windows 会把本轮所有需要下载的文件放进一个并行批次；iOS 和阻塞回退路径仍按顺序请求。若本机已经与云端一致（没有需要下载、删除或写入的文件），下载直接提示「已是最新」，不创建备份、不锁定写入。
- 对旧 `format: 2/3` 仍可下载；第一次上传会完成到 `format: 4` 的迁移。每个同步只需要一次提交，不再为每个 comfort 文件分别提交。
- 槽位文件在仓库中保存为原始文件，不在 `saves/slotN.json` 里做第二层 base64。

## 安全提示

- 令牌以**明文**保存在 `save_sync/config.json` 或 `config.txt`。任何能读取这个存档目录的人或程序都能看到它。请使用只限该私有仓库、仅 Contents 读写的最小权限 fine-grained token；怀疑泄露时立即在 GitHub 撤销。
- `sync.log` 不记录令牌。
- 同步用的数据仓库必须是私有的，但 Git 历史仍会保留旧存档快照；不要把数据仓库改成公开。
- 同步内容不是端到端加密：槽位文件以原始文件保存在 `saves/slots/` 下，comfort 历史以原始文件保存在 `saves/comfort-run-history/` 下，元数据文件只保存哈希和小元数据。

## 限制与已知风险

- 槽位三个文件不做逐项合并，上传/下载是整份槽位快照覆盖；未变化的槽位文件不会重复上传/下载。`comfort-run-history` 按文件增量同步，不传播删除，两边独有的 comfort 文件都会保留。
- 只同步当前槽位的三个存档文件和整个 `comfort-run-history` 文件夹；其他文件夹和其他槽位不参与。
- 首次从旧格式迁移到 `format: 4` 时，需要把现有槽位文件写入 `saves/slots/`；`format: 2` 还会把内嵌的 comfort 文件展开为独立文件，文件多时需要等待。之后只上传新增/变化文件。
- 一次同步的变化合并为一个 GitHub 提交，但很大量的变化仍可能受 GitHub 单次请求大小限制。
- 备份清理只按槽位统计；`backup_limit` 默认 `10`，设为 `0` 可关闭。
- 不支持官方 iOS/Android 版、WebDAV、OneDrive、Google Drive 或自建同步服务。
- iOS 的 HTTPS 请求在独立工作线程中执行；主线程负责 JSON 解析和本地文件处理。iOS 下载仍按文件顺序请求，文件很多时耗时随文件数增加。
- Windows 并行下载批次中的文件共用同一个 210 秒超时。
- 下载后锁定写入依赖 Balatro 的 `Game:save_progress`、`Game:save_settings`、`Game:save_metrics`、`Game:save_notify` 和全局 `save_run`。如果其他模组替换了这些函数或直接写文件，锁定可能失效；下载后仍建议立刻退出并重启。
- 界面文本目前是中文，请把游戏语言设为简体中文/繁体中文。

## 测试与验证

- 所有 Lua 文件通过 Balatro 自带的 LuaJIT 2.0.5 语法加载。
- 40 项模拟测试，覆盖 base64/JSON、HEADER/ETag、配置解析（含 `backup_limit`）、首次上传、无变化、本机更新、云端更新、只检测逻辑、`format: 4` 槽位拆分上传/下载、只传变化槽位文件、删除本地已移除的槽位文件、`format: 2/3` 迁移、GraphQL 单次提交、下载无变化时跳过备份和锁定、Windows 并行下载批次、远端独有 comfort 文件保留、本机独有 comfort 文件保留、备份/恢复、备份数量上限与最早备份删除、扩展路径越界拒绝、旧状态自动上传新扩展、冲突双方、过期冲突、强制上传/下载、损坏快照拒绝、网络/上传失败、分支并发更新拒绝、存档锁定、缺失 `save.jkr` 的覆盖、切换仓库后的旧状态隔离、iOS 三个同步按钮与 PC 两个同步按钮、PC 官方退出在同步中的保护、主菜单钩子延迟安装、主菜单行无黑色面板、快速退出回调、iOS 直接结束进程分支、模组配置页与只复制 token/`backup_limit` 的导入、Windows 异步请求、Windows 原生 `https` 回退、`main.lua` 安装、iOS 失败路径、iOS 桥接懒加载和异步请求调度。
- 测试使用模拟的 LÖVE 文件系统、模拟的 `G`/`Game`、模拟的 GitHub Contents API 和 GraphQL 提交接口；脚本在 `test/core_spec.lua`。
- Windows 版已在 Steamodded 环境下实际加载，并验证过异步连接、`format: 4` 上传迁移、增量上传和并行下载。
- iOS 路径在带 Steamodded 的重打包版上使用过；不同重打包版本的文件共享目录结构可能不同。
- 真实 GitHub 仓库的 Contents API、GraphQL `createCommitOnBranch` 和 `expectedHeadOid` 并发保护已通过外部脚本与模拟测试验证；作者无法保证所有第三方重打包环境都兼容。

### 运行测试

测试需要 LuaJIT 或 Lua 5.1 环境。在仓库根目录运行：

```text
luajit test/core_spec.lua
```

## 版本记录

- `0.5.1`：Windows 下载把本轮变化的槽位文件和 comfort 文件合并到一个并行批次；本机已与云端一致时下载直接提示「已是最新」，不创建备份、不锁定写入、不要求重启；iOS 仍按顺序下载。
- `0.5.0`：远端格式升到 `format: 4`；槽位文件拆分为 `saves/slots/<槽位>/` 独立文件，元数据只保留哈希；只上传/下载变化的槽位和 comfort 文件；一次同步使用 GraphQL `createCommitOnBranch` 合并为一个提交，并用 `expectedHeadOid` 防止并发覆盖；旧 `format: 2/3` 首次上传自动迁移，v0.4.2 及更早版本不再能读取新格式。
- `0.4.2`：PC 上移除模组同步行的重复“退出”按钮，保留官方主菜单的退出按钮并保护同步中的退出操作；iOS 仍保留模组行退出。
- `0.4.1`：增加 Windows 端异步 HTTPS 请求（`SMODS.https.asyncRequest`）、Steamodded 缺失时的原生 `https` 回退，以及 WindowsPC 配置支持。
- `0.4.0`：`comfort-run-history` 改为按文件增量上传/下载（远端格式升到 3，兼容旧 format 1/2 并自动迁移）；新增 `backup_limit`，默认每个槽位保留 10 个备份，超过后删除最早的备份。
- `0.3.3`：在模组菜单增加“配置”页，可从剪贴板导入完整配置文本/JSON，或只复制新 token 更新令牌。
- `0.3.2`：iOS 的退出按钮改为直接结束进程，避免 `love.event.quit()` 在重打包版上停在黑屏。
- `0.3.1`：主菜单改为上传、下载、退出三个按钮；退出为快速退出游戏；移除检测同步/检测连接按钮；去掉按钮区域的黑色面板背景。
- `0.3.0`：主菜单显示四个按钮；新增整个 `comfort-run-history` 文件夹递归同步；远端格式升到 2，同时兼容读取旧格式 1。
- `0.2.5`：读取云端改用 raw 媒体类型，直接解析 manifest；上传成功响应不再做 JSON 解析；用 ETag/HEAD/Git Tree 获取文件 SHA；iOS 网络桥接补充响应头提取。
- `0.2.4`：增加分阶段日志和“测试写入”小请求诊断按钮。
- `0.2.3`：iOS 网络请求放到独立 LÖVE 工作线程，主线程异步恢复操作。
- `0.2.2`：修复 iOS 网络桥接懒加载未传 `mod.id` 的 `No ID was provided` 错误。
- `0.2.1`：移除 iOS 上会导致 `engine/moveable.lua` 崩溃的 `SMODS.UIScrollBox`。
- `0.2.0`：整合 PC/iOS 版本，新增 iOS FFI HTTPS 桥接、存档写入锁、冲突/备份流程。
- `0.1.0`：PC 版初版。

## 第三方

- `lib/json.lua`：rxi/json.lua 0.1.2，MIT License，文件头保留了原始版权与许可声明。

## 许可证

除非另有说明，本项目源码采用 [MIT License](LICENSE)。第三方文件保留其原有许可证。

Balatro 及相关名称、商标和版权归其各自权利人所有。本项目是非官方模组，与 LocalThunk、Playstack 无关联，也未获得其认可或赞助。
