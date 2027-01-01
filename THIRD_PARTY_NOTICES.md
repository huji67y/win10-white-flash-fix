# Third-Party Notices / 调研参考

本项目（Win10 白闪修复 v1.4）的源码与二进制由本项目自行编写和编译，**不包含任何第三方源代码或第三方二进制**。以下公开资料仅用于现象调研、方案讨论和背景参考，不构成代码复用：

| 资料 | 用途 | 链接 |
|---|---|---|
| Windhawk mod `fix-explorer-white-flash` v1.4 | 了解 Explorer 白色中间帧的来源与社区处理思路 | <https://github.com/ramensoftware/windhawk-mods/blob/main/mods/fix-explorer-white-flash.wh.cpp> |
| Windhawk PR #3839 | v1.4 mod 的讨论背景 | <https://github.com/ramensoftware/windhawk-mods/pull/3839> |
| Windhawk PR #6758 | 新窗口创建时 cloak、内容就绪后再显示的思路参考 | <https://github.com/ramensoftware/windhawk-mods/pull/6758> |
| Windhawk PR #5102 | 新窗口白闪处理的另一份社区工作 | <https://github.com/ramensoftware/windhawk-mods/pull/5102> |
| Microsoft `Windows-Dev-Performance` issue #76 | 深色 Explorer 白闪与默认白色背景刷的根因线索 | <https://github.com/microsoft/Windows-Dev-Performance/issues/76> |

说明：

- 上述项目的名称、商标与代码版权归各自权利人所有；本项目与它们没有隶属、赞助或背书关系。
- 本项目没有复制、修改或再分发上述项目的代码/二进制，也没有使用其名称作为本项目名称。
- 本项目调用的 Windows API 与编译器头文件来自操作系统 / Visual Studio 构建环境，未随本仓库再分发。
- 如果未来有贡献者提交了来自其他项目的代码，必须在提交时注明来源与许可证，并补充到本文件。
