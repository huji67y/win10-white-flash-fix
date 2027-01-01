# 发布说明 / Publishing Guide（非商业版）

本文件说明如何把本项目发布到 GitHub 等平台，以及发布前的检查项。许可证是 **PolyForm Noncommercial 1.0.0（禁止商业使用）**，版权人 `huji67y`。

## 1. 推荐发布方式

**推荐：直接上传完整文件夹，或用 Git 推送。**

- 用 Git 推送可以保留文件的原始字节（包括 `.ps1` 的 UTF-8 BOM、换行符），避免脚本在 Windows PowerShell 5.1 中出现乱码或行为差异。
- 如果使用 GitHub 网页上传：选择 “Add file → Upload files”，把整个文件夹的内容拖进去（`bin/` 里的 exe/DLL 也一起上传）；不要只上传 README。
- 如果只想发布源码、不附带二进制：删除 `bin/`，并告诉使用者必须先用 `source/编译.ps1` 编译，把产物放进 `bin/` 后才能运行 `安装.cmd`。

示例命令（把 `<你的仓库地址>` 换成实际地址）：

```powershell
git init
git add .
git commit -m "Initial commit: Win10 White Flash Fix v1.4 (noncommercial)"
git branch -M main
git remote add origin <你的仓库地址>
git push -u origin main
```

> 再次提醒：**本项目不是 OSI 开源许可证项目**。请不要在仓库简介/话题/宣传中称其为 “Open Source” 或 “OSI 开源”；建议用“源码公开（禁止商用）/ source-available, noncommercial”描述。

## 2. 仓库信息建议

- **仓库名**：`win10-white-flash-fix`（或 `Win10WhiteFlashFix`）。
- **Description（可粘贴）**：
  `Windows 10 深色模式白闪修复 v1.4（源码公开，禁止商用 / source-available, noncommercial）。Explorer / Edge 首帧白闪、Explorer 启动最大化功能区时序、深色滚动条。`
- **Topics**：`windows-10`、`explorer`、`white-flash`、`dark-mode`、`cpp`、`noncommercial`（不要加 `open-source` 标签以免争议）。
- **License 选项**：GitHub 页面可能显示 “View license” 或无法自动识别 PolyForm Noncommercial；在 README/LICENSE 中已明确许可即可，不要强行标注为 MIT。
- **README**：直接使用本仓库的 `README.md`。
- **Release（可选）**：可以把整个项目压缩包作为 Release 附件；附件中保留 `LICENSE`、`Required Notice` 和本说明。

## 3. 发布前检查清单

- [ ] `LICENSE` 为 PolyForm Noncommercial 1.0.0，版权人/年份正确（当前：`Copyright (c) 2027 huji67y`），并保留 `Required Notice:` 行。
- [ ] `README.md` 明确写了“禁止商业使用”和“非 OSI 开源”的说明。
- [ ] `THIRD_PARTY_NOTICES.md` 保留参考链接，并确认没有复制第三方代码/二进制。
- [ ] 没有包含个人隐私：用户名、机器名、个人路径、桌面截图、聊天/任务记录、日志、测试证据。
- [ ] `bin/` 中的二进制哈希与 README 一致：
  - `WhiteFlashFix.exe`：`1A4A2005EF2EFEF9811CB99F33DD13125E62704DCC47F7A98D51BF9FCE4E1C44`
  - `WhiteFlashFixHook_v1.4.dll`：`9D6B2B2B7BF5BDE01B1B83078211C6E9348640C3EC04FE9E77CC8E7AF7C65307`
- [ ] `SHA256SUMS.txt` 与文件夹内容一致（如果手动改过文件，需要重新生成/更新哈希清单）。
- [ ] 没有把 `source\build\`、日志、`.old-*`、临时文件提交进仓库（`.gitignore` 已覆盖）。
- [ ] 若接受他人贡献：在合并前明确贡献许可（例如 DCO 或 CLA），避免版权归属不清；商业授权仍由版权人 `huji67y` 决定。

## 4. 关于“源码公开”与“开源”的区别

- PolyForm Noncommercial 允许非商业使用、修改和分发，但**不允许商业使用**；
- OSI 的 Open Source Definition 要求许可证不得限制商业使用，因此本项目不能称为 OSI 认证的开源软件；
- 更准确的描述是 **“源码公开 / source-available / 非商业许可”**。这不影响许可证本身的法律效力，只影响名称/标签的准确性。

## 5. 商业授权

如需商业使用，必须事先取得版权人 `huji67y` 的单独书面授权。建议在仓库主页或 README 中提供你的联系方式（例如邮箱或主页链接），以便商业用户联系；本发布包没有填写具体联系方式，发布前请自行补充。

## 6. 关于通过网盘/聊天工具“直接粘贴”文件

- README、LICENSE、说明文档可以安全地复制粘贴；
- `.ps1` 文件包含中文，发布包原始文件是 **UTF-8 with BOM**。如果从 Markdown 代码块复制后粘贴进 GitHub 网页编辑器，可能变成 UTF-8 without BOM，Windows PowerShell 5.1 下中文提示可能乱码（主要影响显示，逻辑通常是 ASCII/系统路径）。要保证脚本与发布包完全一致，请使用完整文件夹、zip 或 Git 推送，而不是只粘贴脚本文本。
- `bin/` 中的 exe/DLL 是二进制文件，无法通过文本粘贴；请从完整包中上传。
