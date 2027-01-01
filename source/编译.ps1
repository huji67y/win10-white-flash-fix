#Requires -Version 5.1
<#
.SYNOPSIS
  从源码重新编译 Windows 10 白闪修复（C++ 轻量版 v1.4）的宿主与 Hook DLL。

.DESCRIPTION
  使用 VS2022 Build Tools 的 vcvars64.bat 初始化 x64 编译环境，
  以 MSVC cl.exe 编译 wincloak_hook.cpp 与 winhookhost.cpp：
    - x64；
    - /O2 /EHsc /MT /guard:cf /DUNICODE /D_UNICODE；
     - Hook DLL 链接 user32.lib、dwmapi.lib、advapi32.lib、psapi.lib、gdi32.lib；
    - 宿主为 Windows GUI 子系统程序，链接 user32.lib；
    - 产物只写入 source\build，不会复制到 C:\Program Files 或覆盖当前安装目录。

  重新编译的产物不保证与项目 bin\ 中的正式二进制逐字节一致。
  要使用新产物：先停止宿主（停止修复.cmd），把 source\build 下的
  WhiteFlashFix.exe 与 WhiteFlashFixHook_v1.4.dll 复制到 bin\，再运行 安装.cmd。
  若旧 DLL 被占用，安装脚本会使用改名 .old 的方式替换，不会结束用户窗口。

.PARAMETER CheckOnly
  只查找编译环境并打印将要执行的命令，不创建 build 目录、不调用编译器。
  用于在没有编译器或不想编译时确认环境。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\source\编译.ps1 -CheckOnly

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\source\编译.ps1

.NOTES
  需要已安装 Visual Studio 2022 Build Tools（或 VS2022）并勾选
  “使用 C++ 的桌面开发”工作负载（MSVC v143 与 Windows 10 SDK）。
  可通过环境变量 VCVARS64_PATH 指定自定义 vcvars64.bat。
  退出码：
    0  成功（或 -CheckOnly 检查通过）
    2  缺少源码文件或找不到 vcvars64.bat
    3  编译器执行失败
    4  编译命令返回成功但产物缺失
#>
[CmdletBinding()]
param(
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'

$sourceDir = $PSScriptRoot
$buildDir = Join-Path $sourceDir 'build'
$hostSource = Join-Path $sourceDir 'winhookhost.cpp'
$hookSource = Join-Path $sourceDir 'wincloak_hook.cpp'
$outExe = Join-Path $buildDir 'WhiteFlashFix.exe'
$outDll = Join-Path $buildDir 'WhiteFlashFixHook_v1.4.dll'

function Write-CompileInfo {
    param([string]$Text)
    Write-Host ('    ' + $Text)
}

function Find-Vcvars64 {
    $candidates = New-Object System.Collections.Generic.List[string]

    if ($env:VCVARS64_PATH) {
        $candidates.Add([string]$env:VCVARS64_PATH)
    }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path -LiteralPath $vswhere -PathType Leaf) {
        try {
            $installPaths = @(& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null)
            foreach ($installPath in $installPaths) {
                $trimmed = ([string]$installPath).Trim()
                if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
                    $candidates.Add((Join-Path $trimmed 'VC\Auxiliary\Build\vcvars64.bat'))
                }
            }
        } catch {
            # vswhere 调用失败时继续尝试常见安装位置。
        }
    }

    $roots = @()
    if (${env:ProgramFiles(x86)}) { $roots += ${env:ProgramFiles(x86)} }
    if ($env:ProgramFiles) { $roots += $env:ProgramFiles }
    foreach ($root in $roots) {
        foreach ($edition in @('BuildTools', 'Community', 'Professional', 'Enterprise')) {
            $candidates.Add((Join-Path $root ('Microsoft Visual Studio\2022\' + $edition + '\VC\Auxiliary\Build\vcvars64.bat')))
        }
    }

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return $candidate
        }
    }
    return $null
}

Write-Host ''
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Host '  Windows 10 白闪修复（C++ 轻量版 v1.4）—— 源码编译' -ForegroundColor Cyan
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Host ''

if (-not (Test-Path -LiteralPath $hostSource -PathType Leaf) -or -not (Test-Path -LiteralPath $hookSource -PathType Leaf)) {
    Write-Host '[错误] 缺少源码文件：' -ForegroundColor Red
    Write-CompileInfo $hostSource
    Write-CompileInfo $hookSource
    exit 2
}

$vcvars = Find-Vcvars64
if (-not $vcvars) {
    Write-Host '[错误] 没有找到 VS2022 的 vcvars64.bat。' -ForegroundColor Red
    Write-CompileInfo '请安装 Visual Studio 2022 Build Tools（或 VS2022），并勾选“使用 C++ 的桌面开发”工作负载（MSVC v143 + Windows 10 SDK）。'
    Write-CompileInfo '如果编译器装在其它位置，可以设置环境变量 VCVARS64_PATH 指向 vcvars64.bat 后重试。'
    exit 2
}

$hookCommand = 'cl /nologo /O2 /EHsc /MT /guard:cf /DUNICODE /D_UNICODE /LD "' + $hookSource + '" /Fe:"' + $outDll + '" /link /guard:cf /DYNAMICBASE /NXCOMPAT /HIGHENTROPYVA user32.lib dwmapi.lib advapi32.lib psapi.lib gdi32.lib'
$hostCommand = 'cl /nologo /O2 /EHsc /MT /guard:cf /DUNICODE /D_UNICODE "' + $hostSource + '" /Fe:"' + $outExe + '" /link /SUBSYSTEM:WINDOWS /guard:cf /DYNAMICBASE /NXCOMPAT /HIGHENTROPYVA user32.lib'

Write-Host '编译环境：' -ForegroundColor Cyan
Write-CompileInfo ('vcvars64.bat：' + $vcvars)
Write-CompileInfo ('源码目录：' + $sourceDir)
Write-CompileInfo ('产物目录：' + $buildDir)
Write-CompileInfo '目标架构：x64（vcvars64.bat 初始化）'
Write-CompileInfo '编译选项：/O2 /EHsc /MT /guard:cf /DUNICODE /D_UNICODE'
Write-CompileInfo 'Hook DLL 链接库：user32.lib、dwmapi.lib、advapi32.lib、psapi.lib、gdi32.lib'
Write-Host ''
Write-Host '将要执行的编译命令：' -ForegroundColor Cyan
Write-CompileInfo ('[1/2] ' + $hookCommand)
Write-CompileInfo ('[2/2] ' + $hostCommand)
Write-Host ''

if ($CheckOnly) {
    Write-Host '[检查完成] 已找到 vcvars64.bat 与两份源码；-CheckOnly 模式未创建目录、未调用编译器。' -ForegroundColor Green
    Write-Host '去掉 -CheckOnly 后重新运行即可真正编译，产物只写入 source\build。'
    exit 0
}

try {
    if (-not (Test-Path -LiteralPath $buildDir -PathType Container)) {
        New-Item -ItemType Directory -Path $buildDir -Force -ErrorAction Stop | Out-Null
    }
} catch {
    Write-Host ('[错误] 无法创建产物目录 {0}：{1}' -f $buildDir, $_.Exception.Message) -ForegroundColor Red
    exit 2
}

$compileCommand = 'call "' + $vcvars + '" >nul && cd /d "' + $buildDir + '" && (' + $hookCommand + ') && (' + $hostCommand + ')'
Write-Host '开始编译（首次运行 vcvars64.bat 可能需要几秒）...' -ForegroundColor Cyan
Write-Host ''
$buildExitCode = 0
try {
    & cmd.exe /d /s /c $compileCommand
    $buildExitCode = $LASTEXITCODE
} catch {
    Write-Host ('[错误] 调用编译命令时出错：' + $_.Exception.Message) -ForegroundColor Red
    exit 3
}
Write-Host ''
if ($buildExitCode -ne 0) {
    Write-Host ('[错误] 编译失败，退出码 {0}。请查看上方编译器输出。' -f $buildExitCode) -ForegroundColor Red
    Write-CompileInfo '常见原因：未安装“使用 C++ 的桌面开发”工作负载、Windows SDK 缺失、源码被修改后出现语法错误、杀毒软件拦截编译器。'
    exit 3
}

$missingOutputs = @()
foreach ($output in @($outExe, $outDll)) {
    if (-not (Test-Path -LiteralPath $output -PathType Leaf)) {
        $missingOutputs += $output
    }
}
if ($missingOutputs.Count -gt 0) {
    Write-Host '[错误] 编译命令返回成功，但没有找到以下产物：' -ForegroundColor Red
    foreach ($item in $missingOutputs) { Write-CompileInfo $item }
    exit 4
}

Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Host '[成功] 编译完成，产物只写入 source\build：' -ForegroundColor Green
foreach ($output in @($outExe, $outDll)) {
    $item = Get-Item -LiteralPath $output
    $hash = (Get-FileHash -LiteralPath $output -Algorithm SHA256).Hash
    Write-CompileInfo ('{0}  {1:N0} 字节  SHA256 {2}' -f $item.Name, $item.Length, $hash)
}
Write-Host ''
Write-CompileInfo '正式安装目录（C:\Program Files\Win10WhiteFlashFix）没有被本脚本修改。'
Write-CompileInfo '若要部署新编译的版本：先运行 停止修复.cmd，把 source\build 下的两个文件复制到 bin\，再运行 安装.cmd。'
Write-CompileInfo '旧 Hook DLL 若正被 Explorer/Edge 等进程加载，安装脚本会把它改名为 .old 后放入新文件；不会关闭用户窗口。'
Write-CompileInfo '更换 DLL 后，建议关闭所有 Edge 窗口并重启资源管理器，让新版本在所有目标进程中生效。'
Write-CompileInfo '重新编译的二进制没有数字签名，SHA256 通常与项目 bin\ 中的正式二进制不同。'
Write-Host ('=' * 68) -ForegroundColor DarkCyan
exit 0
