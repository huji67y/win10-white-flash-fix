# 设计、根因与测试说明（v1.4）

本文记录 Win10 白闪修复 v1.4（Windows 10 深色模式）的设计依据、关键实现和验证结果。测试环境：Windows 10 专业版 19045 x64，2560×1440 物理分辨率（125% 缩放），单显示器，深色模式，Edge 153.0.4234.48；最小化/最大化动画关闭。

---

## 1. 问题背景

Windows 10 在深色模式下存在几类首帧/重绘问题：

1. Edge 新窗口在内容绘制前，合成器会先呈现白色空白帧；
2. Explorer 打开 / 最大化 / 还原 / 拖动时，窗口默认背景擦除或 DirectUI 首帧会露出白色；
3. Explorer **启动即最大化**时，顶层窗口先擦除，而功能区（UIRibbon）子窗口的创建、子类化和首次擦除时序被压缩；
4. Explorer 深色模式下滚动条仍为浅色主题。

调研参考的社区资料（仅参考思路，未复用代码）：Windhawk `fix-explorer-white-flash` v1.4、相关 PR，以及 Microsoft `Windows-Dev-Performance` issue #76（深色 Explorer 仍使用白色背景刷；Win10 未修复）。

---

## 2. 方案演进与取舍

- **A1（抑制 `WM_ERASEBKGND`）**：不可行。不擦白不会让背景变深，仍会有白色来源。
- **B 层（拦截 `BitBlt` / `FillRect` 等 GDI 绘制，或叠加旧画面）**：会增加覆盖层/异步重绘复杂度，并可能产生可见深色空白；v4 阶段已移除。
- **A2-only**：只把目标窗口的 `WM_ERASEBKGND` 背景改为 `#202020`，其他保持原生。实测可消除 Explorer 的白色首帧，且无覆盖层、无冻结。
- **Explorer 不使用 cloak**：保持“Explorer 零延迟”的设计目标；只有 Edge 普通新窗口使用约 500 ms 的 cloak。
- **v1.2 的缩放覆盖层不再保留**：属于历史实验路径，与 A2-only 设计冲突。

---

## 3. v1.3 启动即最大化问题的复现

在已安装 v1.3 的环境下，用“启动即最大化”（`Start-Process explorer.exe <目录> -WindowStyle Maximized`）启动新窗口：

- 窗口出现时**功能区大面积空白**，只显示“历史记录”；窗口保持该状态直到尺寸改变；
- 缩小再放大后功能区完整出现；
- 说明问题与创建/显示时序有关，但并非单纯“功能区子窗口未被子类化”。

### 3.1 分层对照实验

使用仅用于定位的诊断构建（带日志和模式开关，不随项目发布），逐个关闭/调整填充与子类化：

| 模式 | 含义 | 结果 |
|---|---|---|
| 0 | 等价 v1.3：顶层 + 功能区均填充；功能区子类化按旧时机 | 功能区空白（亮度标准差约 8.8；完整约 33–38） |
| 1 | 功能区不填充（仍子类化） | 功能区部分绘制 |
| 2 | 功能区不子类化 | 功能区部分绘制（与模式 1 近似） |
| 3 | 关闭全部深色填充（仍子类化） | 功能区完整；首个窗口帧顶部 800 行白像素 **77.014%**，功能区区域白像素最多 **0.652%** |
| 5 | 顶层填充排除**所有**可见子窗口；功能区不填充 | 功能区完整；首个窗口帧白 **14.897%**，共 3 帧 >2% |
| 6 | 顶层填充**仅排除可见功能区**；功能区填充保留 | 功能区完整；顶部白峰值 0.641%，功能区 0.652%，0 帧 >2% |
| 7 | 顶层填充仅排除功能区；功能区不填充 | 功能区完整；顶部白峰值 0.638%，功能区 0.652%，0 帧 >2% |

结论：

1. **本机启动即最大化的白闪主要在功能区下方的内容区**（模式 3 中内容区白 77%，功能区仅 0.65%）；功能区本身默认绘制是深色的。
2. v1.3 的 A2 顶层填充虽挡住了内容区白闪，但**晚于功能区绘制执行，覆盖了已经绘制的功能区**（模式 0/1/2），导致功能区空白。
3. 若为了不覆盖功能区而排除所有子窗口（模式 5），功能区保住了，但未绘制的内容区白色会露出来（14.9%，3 帧 >2%）。
4. 正确折中：**顶层填充只排除可见功能区**（模式 6/7）；其余客户区继续用深色覆盖，功能区由自身子类化/自绘负责。

---

## 4. v1.4 实现

源码：`source/wincloak_hook.cpp`、`source/winhookhost.cpp`。宿主加载同目录的 `WhiteFlashFixHook_v1.4.dll`，通过全局 `WH_CBT` 钩子注入新建窗口的 GUI 进程。

### 4.1 创建即子类化（对应“方案一”的事件驱动思路）

在 `CBTProc` 的 `HCBT_CREATEWND` 中，对 `explorer.exe` 进程：

- 若类名为 `UIRibbonCommandBar` 或 `UIRibbonWorkPane`，立即 `InstallSubclass(hwnd)`；
- 保留 `ScrollBar` 的深色主题处理；
- 顶层 `CabinetWClass` / `ExploreWClass` 仍按原逻辑子类化。

`HCBT_CREATEWND` 早于 `EVENT_OBJECT_CREATE`；因此不需要额外安装 `SetWinEventHook`。使用固定大小的 `g_entries[]` + `FindEntry()` 去重，`WM_NCDESTROY` 时清理条目并转发旧窗口过程；无需 `SetProp`。

### 4.2 顶层擦除兜底

在目标子类窗口过程的 `WM_ERASEBKGND` 命中顶层 Cabinet 时：

1. 先 `InstallRibbonSubclasses(hwnd)` 枚举已有功能区子窗口补漏；
2. `SaveDC` → 枚举并 `ExcludeClipRect` 所有可见功能区窗口（`UIRibbonCommandBarDock` / `UIRibbonCommandBar` / `UIRibbonWorkPane`）→ `FillRect(#202020)` → `RestoreDC`。

功能区窗口自身的 `WM_ERASEBKGND` 仍按 A2 规则填充 `#202020`。

### 4.3 其他保留逻辑

- `WM_SHOWWINDOW`、`WM_SIZE` 后的功能区枚举逻辑保留；
- **Edge**：仅顶层、无 owner、非 toolwindow 的 `Chrome_WidgetWin_1`；首次 `WM_SHOWWINDOW` 时先创建独立线程（失败则不 cloak），再调用 `DwmSetWindowAttribute(DWMWA_CLOAK, TRUE)`；线程 `Sleep(500)` 后取消 cloak，失败每 100 ms 重试，最多 25 次；不做 GDI Hook；
- **深色滚动条**：打开 uxtheme 导入表钩子，对 `ScrollBar` 类使用 `DarkMode_Explorer::Scrollbar`；
- 不使用覆盖层、GDI `BitBlt`/`FillRect` 拦截、旧画面缩放或 Explorer cloak。

---

## 5. 验证方法

- **高频顶部带探针**：独立 GDI `BitBlt` 抓取屏幕顶部 800 行，逐帧统计：
  - `band_white`：顶部 800 行白像素比例（RGB 均 ≥235）；
  - `ribbon_white`：功能区区域（物理 y=29..185，全宽）白像素比例；
  - 只运行探针时实测 60 fps 左右（59.9–60.3；另一次安装后验证 82.6 fps，取决于当时采集耗时）；
  - 全屏辅助检查使用 1440 行，实测 55.6 fps。
- **窗口出现判定**：`rel>0` 起第一帧满足“顶部带均值 <45 或白像素 >5%”；此前旧前台画面的白像素单列，不计入 Explorer 启动指标。
- **功能区完整性**：最终帧功能区带（y=40..160）亮度均值/标准差；完整功能区标准差异常约 33–38，v1.3 空白约 8.8；以 ≥25 判定完整，并人工查看截图。
- **常规缩放回归**：按钮最大化、双击还原、逐步 grow/shrink 等，由独立 ResizeProbe 记录逐帧窗口矩形与白像素/内容缺失/blank 指标。

---

## 6. 验证结果

### 6.1 启动即最大化（v1.4）

| 启动方式 | 采样 fps | 窗口出现后顶部 800 行白峰值 | 功能区白峰值 | >2% 帧数 | 最终功能区标准差 |
|---|---:|---:|---:|---:|---:|
| 冷启动 1（重启 Explorer + 直接最大化） | 59.9 | 0.271% | 0.652% | 0 / 0 | 37.15 |
| 冷启动 2 | 60.2 | 0.313% | 0.652% | 0 / 0 | 37.15 |
| 冷启动 3 | 60.2 | 0.312% | 0.652% | 0 / 0 | 37.15 |
| 冷启动 4 | 60.3 | 0.264% | 0.652% | 0 / 0 | 37.15 |
| 快捷方式“运行方式：最大化” | 60.1 | 0.311% | 0.652% | 0 / 0 | 37.15 |
| `start /max explorer.exe "<目录>"` | 60.2 | 0.321% | 0.652% | 0 / 0 | 37.15 |
| `start /max explorer.exe`（无参数） | 60.0 | 0.907% | 0.276% | 0 / 0 | 33.73 |
| System32 大目录 | 60.1 | 0.285% | 0.621% | 0 / 0 | 36.61 |
| 全屏辅助检查（1440 行） | 55.6 | 0.263% | 0.652% | 0 / 0 | 36.94 |

窗口出现前旧画面的顶部白峰值约 2.1–3.0%（功能区带约 0.36–4.82%，取决于旧前台窗口），不计入上表。

### 6.2 一致性与回归

- **启动即最大化 vs 还原后再最大化**：功能区区域逐像素一致（meanAbsDiff = 0.000，像素差 >30 的比例 0.000%）；两者亮度均值/标准差均为 34.87 / 37.50。
- **常规 Explorer 回归**：打开、按钮最大化、双击还原、grow、shrink 均 0 帧白像素超阈值；自动指标窗口区白峰值 0.91–1.01%；grow/shrink 无内容缺失帧；max/restore 各有 1 帧已知深色过渡（不是白闪）。
- **Edge 回归**：普通冷启动 0 帧超阈值、热开新窗口 0 帧超阈值；`--start-maximized` 为已知限制（5 帧，峰值 96.14%）；测试后窗口均可见、`cloaked=0`。
- 测试期间无 explorer 的 Application Error / Hang / Popup 记录。

---

## 7. 已知限制与未覆盖

- 仅 1 台显示器、125% 缩放；多显示器、混合 DPI 未验证；探针 `ribbon_white` ROI 为 125% 下固定坐标。
- 60 fps 主指标覆盖顶部 800 行；全屏检查为 55.6 fps、1440 行。
- Edge 普通新窗口固定约 500 ms 隐藏：极端慢启动（>500 ms）仍可能白闪。
- Edge `--start-maximized`（创建即最大化）仍可能白闪，本版不处理。
- Explorer 最大化/还原仍可能存在极短暂深色过渡帧（不是白闪）。
- 未做 1–3 天真实日常长测；未自动化 Edge 任务栏悬停预览。
- 未签名二进制可能被 SmartScreen/安全软件提示。

---

## 8. 参考链接

- Windhawk mod `fix-explorer-white-flash` v1.4：<https://github.com/ramensoftware/windhawk-mods/blob/main/mods/fix-explorer-white-flash.wh.cpp>
- Windhawk PR #3839：<https://github.com/ramensoftware/windhawk-mods/pull/3839>
- Windhawk PR #6758：<https://github.com/ramensoftware/windhawk-mods/pull/6758>
- Windhawk PR #5102：<https://github.com/ramensoftware/windhawk-mods/pull/5102>
- Microsoft `Windows-Dev-Performance` issue #76：<https://github.com/microsoft/Windows-Dev-Performance/issues/76>

再次说明：以上仅作调研参考，本项目不包含其代码或二进制。
