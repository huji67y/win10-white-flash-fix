# Win10 白闪修复 v1.4（非商业版）

一个轻量的原生 C++ 工具，用于减少/消除 Windows 10 x64 深色模式下：

- Microsoft Edge 新窗口的白色首帧；
- 文件资源管理器打开 / 最大化 / 还原 / 拖动时的白色首帧；
- 资源管理器**启动即最大化**时功能区（UIRibbon）子窗口创建、子类化、擦除时序错位；
- 资源管理器深色滚动条缺失。

项目无 GUI、无托盘、不使用 Windhawk、不联网、不收集数据。修复以登录计划任务启动的宿主进程形式运行，约 1 MB 实际常驻内存，CPU 空闲占用接近 0。

> 非微软官方项目；与 Microsoft、Windhawk 及其作者无关联。按“现状”提供，不提供任何担保。仅支持 Windows 10 x64 深色模式。

> **许可证：** PolyForm Noncommercial 1.0.0（**禁止商业使用**）。严格来说，带“禁止商用”限制的许可证不属于 OSI 定义的 open source license；本项目属于 source-available / 非商业源码许可。

---

## 功能与设计

### Explorer

- **A2 深色擦除**：只把目标窗口的 `WM_ERASEBKGND` 背景填充为 `#202020`，不引入覆盖层、不冻结画面、不做旧画面缩放，Explorer 无延迟、不 cloak。
- **启动即最大化时序修复（v1.4）**：
  - 在现有全局 `WH_CBT` 钩子的 `HCBT_CREATEWND` 中，对 `UIRibbonCommandBar` / `UIRibbonWorkPane` 创建即子类化（比 `EVENT_OBJECT_CREATE` 更早）；
  - 在顶层 `CabinetWClass` 的 `WM_ERASEBKGND` 开头再兜底枚举一次功能区子窗口；
  - 顶层填充时排除**可见功能区**（`UIRibbonCommandBarDock` / `UIRibbonCommandBar` / `UIRibbonWorkPane`），避免覆盖已经绘制的功能区；其余客户区（包括尚未绘制的白色内容区）仍被深色覆盖。
- **深色滚动条**：通过 uxtheme 导入表钩子为 `ScrollBar` 使用深色主题。

### Edge

- 普通新窗口首次 `WM_SHOWWINDOW` 时，先隐藏约 **500 ms** 再显示；由独立线程负责取消隐藏；线程创建失败则不隐藏；取消隐藏失败会短重试。
- 不做 GDI Hook，不拦截绘制。
- `--start-maximized`（创建即最大化）仍为已知限制。

### 不包含

- v1.2 的旧画面缩放覆盖层；
- Windhawk 依赖或任何第三方二进制；
- Explorer 的 cloak / 延迟；
- 遥测、日志上传或联网行为。

---

## 目录结构

```
.
├─ LICENSE                   PolyForm Noncommercial 1.0.0（禁止商用）
├─ README.md                 本文件
├─ PUBLISHING.md             发布到 GitHub 的步骤与检查清单
├─ THIRD_PARTY_NOTICES.md    调研参考链接（未包含第三方代码）
├─ .gitignore
├─ 安装.cmd / 查看状态.cmd / 启动修复.cmd / 停止修复.cmd / 卸载.cmd
├─ bin/
│  ├─ WhiteFlashFix.exe              预编译宿主（v1.4）
│  └─ WhiteFlashFixHook_v1.4.dll     预编译 Hook DLL（v1.4）
├─ scripts/                  PowerShell 5.1 安装/状态/启停/卸载脚本
├─ source/
│  ├─ wincloak_hook.cpp     Hook DLL 源码
│  ├─ winhookhost.cpp       宿主源码
│  ├─ 编译.ps1              源码编译脚本
│  └─ 编译说明.md
└─ docs/
   └─ DESIGN.md             根因、实现与测试摘要（无个人信息）
```

`bin/` 中附带官方预编译产物，方便直接安装；也可以从 `source/` 自行编译。

### 官方预编译产物

| 文件 | 大小 | SHA256 |
|---|---:|---|
| `bin/WhiteFlashFix.exe` | 132,608 | `1A4A2005EF2EFEF9811CB99F33DD13125E62704DCC47F7A98D51BF9FCE4E1C44` |
| `bin/WhiteFlashFixHook_v1.4.dll` | 114,176 | `9D6B2B2B7BF5BDE01B1B83078211C6E9348640C3EC04FE9E77CC8E7AF7C65307` |

源码哈希：

| 文件 | SHA256 |
|---|---|
| `source/wincloak_hook.cpp` | `56B7503EC566735B3F1C99AD537FDF97A53F628198931431E51BEEE0BF6C7007` |
| `source/winhookhost.cpp` | `697C4A6484A45316EBDB4E91D98B7A066001D7600A659B230B080B8C5EC9DED7` |

---

## 环境要求

- Windows 10 x64（本机测试环境：Windows 10 专业版 19045，
- 深色模式（浅色模式下本工具不生效，保持系统原生行为）；
- 安装需要管理员权限（安装脚本会自动请求 UAC）；
- 自行编译需要 Visual Studio 2022 Build Tools（“使用 C++ 的桌面开发”工作负载，MSVC v143 + Windows 10 SDK）。

---

## 从源码构建

```powershell
# 只检查编译环境，不产生文件
powershell -NoProfile -ExecutionPolicy Bypass -File .\source\编译.ps1 -CheckOnly

# 编译（产物写入 source\build\）
powershell -NoProfile -ExecutionPolicy Bypass -File .\source\编译.ps1
```

`编译.ps1` 使用 MSVC x64，`/O2 /EHsc /MT /guard:cf /DUNICODE /D_UNICODE`，并开启 CFG / DYNAMICBASE / NXCOMPAT / HIGHENTROPYVA。详细说明见 `source/编译说明.md`。

重新编译的二进制通常与 `bin/` 中的预编译产物**哈希不同**（链接加固选项、编译器版本/时间戳等），功能应等价。若要使用自编译版本：

1. 运行 `停止修复.cmd`；
2. 把 `source\build\WhiteFlashFix.exe` 与 `source\build\WhiteFlashFixHook_v1.4.dll` 覆盖到 `bin\`；
3. 运行 `安装.cmd`，再按需重启 Explorer / Edge。

---

## 安装与使用

1. 双击根目录的 **`安装.cmd`**（UAC 选择“是”）。脚本会：
   - 停止旧的 `WhiteFlashFix.exe` 宿主（不关闭 Explorer / Edge / 其他窗口）；
   - 复制 `bin\WhiteFlashFix.exe`、`bin\WhiteFlashFixHook_v1.4.dll` 到 `C:\Program Files\Win10WhiteFlashFix`；
   - 注册/更新登录计划任务 `Win10WhiteFlashFix`（当前用户登录触发、Interactive、最高权限、电池允许、不限时、失败重启 3 次/1 分钟、IgnoreNew）；
   - 启动宿主并做基础验证。
2. 安装脚本不会关闭已打开的应用。若 Explorer / Edge 正在运行旧版本，请关闭所有资源管理器窗口后重新打开（或注销/重启），并关闭所有 Edge 窗口后重新打开，让新版本 Hook 加载到这些进程。
3. 双击 **`查看状态.cmd`**（只读）确认：计划任务 Running、宿主正在运行、加载 `WhiteFlashFixHook_v1.4.dll` 的进程存在。

其他入口：

| 入口 | 作用 |
|---|---|
| `安装.cmd` | 安装 / 升级 / 修复（可重复运行） |
| `查看状态.cmd` | 只读状态检查（任务、宿主、CPU 采样、DLL 加载、哈希） |
| `启动修复.cmd` | 启用计划任务并启动宿主 |
| `停止修复.cmd` | 禁用计划任务并停止宿主；不关闭应用、不删除安装目录 |
| `卸载.cmd` | 停止宿主、删除任务和安装目录；不删除本仓库 |

注意：停止宿主不会从已运行的 Explorer / Edge 等进程中卸载已被固定的 Hook DLL；需要完全恢复原生状态时，停止后重启 Explorer（或重启电脑）。卸载时若 DLL 仍被运行中的进程占用，脚本会提示并尝试在窗口关闭后清理。

---

## 验证摘要

以下为本项目在 Windows 10 19045、2560×1440（125%）、单显示器、深色模式下的实测数据；测量工具为独立的高频顶部带抓帧探针（只运行探针时约 60 fps，抓取屏幕顶部 800 行；功能区区域按物理 y=29..185 统计）。旧前台窗口的白像素不计入启动后的指标。

### 启动即最大化

| 场景 | 采样 fps | 窗口出现后顶部 800 行白峰值 | 功能区白峰值 | >2% 帧数 | 功能区最终完整 |
|---|---:|---:|---:|---:|---|
| 冷启动 ×4（每次重启 Explorer） | 59.9–60.3 | 0.264–0.313% | 0.652% | 0 | 是 |
| 快捷方式“运行方式：最大化” | 60.1 | 0.311% | 0.652% | 0 | 是 |
| `start /max explorer.exe "<目录>"` | 60.2 | 0.321% | 0.652% | 0 | 是 |
| `start /max explorer.exe`（无参数） | 60.0 | 0.907% | 0.276% | 0 | 是 |
| `C:\Windows\System32` 大目录 | 60.1 | 0.285% | 0.621% | 0 | 是 |
| 全屏辅助检查（1440 行） | 55.6 | 0.263% | 0.652% | 0 | 是 |

- **启动即最大化 vs 还原后再最大化**：功能区区域逐像素一致（meanAbsDiff = 0.000，像素差 >30 的比例 0.000%）。
- **常规 Explorer 回归**：打开、按钮最大化、双击还原、grow、shrink 均 0 帧白像素超阈值；自动指标窗口区白峰值 0.91–1.01%；grow/shrink 无内容缺失帧；max/restore 各有 1 帧已知深色过渡。
- **Edge 回归**：普通冷启动 0 帧超阈值、热开新窗口 0 帧超阈值；`--start-maximized` 为已知限制（5 帧，峰值 96.14%）；测试后窗口均可见、`cloaked=0`。

### 根因对照（诊断构建，非发布二进制）

- v1.3 在启动即最大化时：功能区大面积空白（只剩“历史记录”），缩小再放大后恢复；
- 关闭全部深色填充的对照：首个窗口帧顶部 800 行白像素 **77.014%**，功能区区域仅 **0.652%**——启动白闪主要来自功能区下方的内容区；
- 顶层填充排除**所有**可见子窗口的对照：功能区完整，但内容区露出白色（首帧 14.897%，共 3 帧 >2%）；
- 顶层填充**只排除可见功能区**：功能区完整，顶部白峰值 ≤0.65%，0 帧 >2%。

更完整的根因与实验说明见 [`docs/DESIGN.md`](docs/DESIGN.md)。

---

## 已知限制

- 仅支持 Windows 10 x64、深色模式；不保证适用于 Windows 11 或其他系统版本。
- 多显示器、混合 DPI（100% / 125% / 150% 等）未验证。
- Edge 普通新窗口固定隐藏约 500 ms：极端慢启动（>500 ms）仍可能露出白闪。
- Edge `--start-maximized`（创建即最大化）仍可能白闪，本版不处理。
- Explorer 最大化 / 还原仍可能出现极短暂深色过渡帧（不是白闪）。
- 60 fps 主指标覆盖屏幕顶部 800 行；全屏辅助检查为 55.6 fps、1440 行。
- 未做 1–3 天真实日常长测；未自动化 Edge 任务栏悬停预览。
- 构建产物未签名，下载/运行 exe 时可能触发 SmartScreen 或杀软提示。

---

## 行为与安全披露

本工具会：

- 通过计划任务运行一个后台宿主进程 `WhiteFlashFix.exe`；
- 使用全局 `WH_CBT` 钩子，把 `WhiteFlashFixHook_v1.4.dll` 注入新建窗口的 GUI 进程；
- 在目标进程中子类化 Explorer 顶层窗口与功能区窗口，并拦截其 `WM_ERASEBKGND`；
- 修改目标进程中 uxtheme 的导入表槽位（仅用于深色滚动条）；
- 对普通 Edge 新窗口调用 DWM cloak 约 500 ms。

这些行为属于系统级窗口/绘制修改，可能被安全软件或 SmartScreen 标记。工具不联网、不写日志、不收集数据。请只从可信来源获取本程序，并自行评估使用风险。

---

## 调研参考与致谢（未包含其代码/二进制）

- Windhawk mod `fix-explorer-white-flash` v1.4：<https://github.com/ramensoftware/windhawk-mods/blob/main/mods/fix-explorer-white-flash.wh.cpp>
- Windhawk PR #3839：<https://github.com/ramensoftware/windhawk-mods/pull/3839>
- Windhawk PR #6758（新窗口 cloak）：<https://github.com/ramensoftware/windhawk-mods/pull/6758>
- Windhawk PR #5102（新窗口 fix-white-flash）：<https://github.com/ramensoftware/windhawk-mods/pull/5102>
- Microsoft `Windows-Dev-Performance` issue #76：<https://github.com/microsoft/Windows-Dev-Performance/issues/76>

以上公开资料仅用于现象调研和方案讨论；本仓库不包含其代码或二进制。详见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。

---

## AI 辅助说明

本项目代码与文档在 AI 编程助手协助下编写和整理。发布或再分发前，请自行核对所使用 AI 服务的条款及当地法律对 AI 辅助内容的披露/版权要求。

---

## 许可证

本项目采用 **PolyForm Noncommercial License 1.0.0**（**禁止商业使用**），全文见 [`LICENSE`](LICENSE)。

**版权人 / 许可人：** `huji67y`（2027）

要点（以 `LICENSE` 全文为准）：

- **允许：** 为非商业目的使用、修改、分发本项目及其衍生作品；个人学习/研究/业余项目、慈善组织、教育机构、公共研究组织、公共安全/卫生组织、环保组织、政府机构等属于允许的非商业用途。
- **禁止：** 任何商业用途，包括以商业优势或金钱报酬为主要目的的使用、修改、分发或提供服务。
- **分发条件：** 必须随附本许可证（或其 URL）以及 `Required Notice:` 行；不得再许可或转让许可。
- **商业授权：** 如需商业使用，必须事先取得版权人 `huji67y` 的单独书面授权。
- **免责声明：** 软件按“现状”提供，不附带任何明示或默示担保。

> 说明：按照 OSI 的开源定义，许可证不得限制商业使用。因此本项目**不是**严格意义上的 OSI “开源软件”，更准确的称呼是 **source-available（源码公开）/ 非商业许可**。本项目的文件夹与发布物统一使用“非商业版”命名。
