#Requires -Version 5.1
<#
.SYNOPSIS
  启用修复：启用计划任务 Win10WhiteFlashFix 并立即启动宿主。

.DESCRIPTION
  适用于之前运行过 停止修复.cmd / stop.ps1 的情况。
  - 启用计划任务：下次登录时会自动启动宿主；
   - 如果宿主当前没有运行，则立即通过任务计划程序启动并验证；
   - 如果宿主已经在运行，不会重复启动（宿主自带互斥量，重复运行也会直接退出）。
  - 安全检查：如果安装目录中残留的当前版本 Hook DLL（WhiteFlashFixHook_v1.4.dll）
    的 .old-* 仍被进程加载
    （文件被锁定），且当前没有宿主在运行，则拒绝启动并提示先重启 Windows，
    避免旧、新版本 Hook DLL 同时注入同一进程导致崩溃。

  本脚本不会安装文件，也不会修改任务的动作或其它设置。
  如果任务不存在，请先运行 安装.cmd 重新安装/修复。

.PARAMETER NoPause
  结束后不等待回车。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start.ps1

.NOTES
  需要管理员权限：脚本会自动请求 UAC 提升。
  退出码：
    0  已启用并启动（或宿主本来就在运行）
    2  尚未安装、任务不存在或安装文件不完整
    3  启用任务失败，或启动后未检测到宿主
    4  检测到旧版 Hook DLL 仍被加载；为安全起见未启动，需要先重启 Windows
    5  未获得管理员权限
#>
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$commonPath = Join-Path $PSScriptRoot '_common.ps1'
if (-not (Test-Path -LiteralPath $commonPath)) {
    Write-Host '[错误] 缺少 scripts\_common.ps1，发布包不完整。' -ForegroundColor Red
    exit 2
}
. $commonPath

if (-not (Test-IsAdmin)) {
    $forward = @()
    if ($NoPause) { $forward += '-NoPause' }
    Request-Administrator -ScriptPath $PSCommandPath -ForwardArguments $forward -NoPause:$NoPause
}

Write-Title $script:AppTitle
Write-Host '  启用并启动修复' -ForegroundColor DarkGray
Write-Host ''

# 安全检查：当前版本的旧 Hook DLL 若仍被占用，先阻止启动，避免同名新旧 DLL 同时注入。
$oldHookFiles = @(Get-ChildItem -LiteralPath $script:InstallDir -Filter ($script:DllName + '.old-*') -File -ErrorAction SilentlyContinue)
$lockedOldHookFiles = @()
foreach ($oldHookFile in $oldHookFiles) {
    try {
        $stream = [System.IO.File]::Open($oldHookFile.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $stream.Close()
        try { Remove-Item -LiteralPath $oldHookFile.FullName -Force -ErrorAction Stop } catch { }
    } catch {
        $lockedOldHookFiles += $oldHookFile
    }
}
if ($lockedOldHookFiles.Count -gt 0) {
    $preHosts = @(Get-HostProcesses)
    if ($preHosts.Count -eq 0) {
        Write-Fail ('检测到当前版本的旧 Hook DLL 仍被运行中的进程占用，不能安全启动新宿主：' + $script:DllName)
        foreach ($lockedFile in $lockedOldHookFiles) {
            Write-Info ('被占用：' + $lockedFile.FullName)
        }
        Write-Info '旧、新版本的 Hook DLL 同时注入同一进程可能导致该进程 0xC0000409 崩溃。'
        Write-Info '请重启 Windows（或注销并重新登录，确保占用旧 DLL 的程序已退出），新宿主会在登录时自动启动。'
        Write-Info '重启后再运行 查看状态.cmd 确认即可；不要在旧进程仍加载旧 DLL 时手动启动。'
        Exit-Script -Code 4 -NoPause:$NoPause
    }
    else {
        Write-Warn '检测到当前版本的旧 Hook DLL 仍被其他进程占用；当前已有宿主在运行，本次不会重复启动，建议找方便时重启 Windows 清理。'
    }
}

# 前置检查：安装文件与计划任务
if (-not (Test-Path -LiteralPath $script:InstalledExe -PathType Leaf) -or -not (Test-Path -LiteralPath $script:InstalledDll -PathType Leaf)) {
    Write-Fail ('安装目录中缺少文件：' + $script:InstallDir)
    Write-Info '请先运行 安装.cmd 完成安装或修复。'
    Exit-Script -Code 2 -NoPause:$NoPause
}

$task = Get-TaskObject
if ($null -eq $task) {
    Write-Fail ('计划任务 {0} 不存在，无法启用。' -f $script:TaskName)
    Write-Info '请先运行 安装.cmd 重新安装/修复，然后再使用 启动修复.cmd。'
    Exit-Script -Code 2 -NoPause:$NoPause
}

Write-Section '1/3 启用计划任务'
Write-Info ('当前任务状态：' + $task.State)
$enabledNow = $false
try {
    $afterEnable = Enable-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
    $enabledNow = $true
} catch {
    # 某些情况下任务已是启用状态，Enable 可能返回错误；下面读取状态确认。
}
$task = Get-TaskObject
if ($null -eq $task) {
    Write-Fail '启用后无法读取计划任务 Win10WhiteFlashFix。'
    Exit-Script -Code 3 -NoPause:$NoPause
}
if ([string]$task.State -eq 'Disabled') {
    Write-Fail ('启用计划任务失败，当前状态仍为 Disabled。')
    Write-Info '请以管理员身份重试，或在“任务计划程序”中手动启用 Win10WhiteFlashFix。'
    Exit-Script -Code 3 -NoPause:$NoPause
}
if ($enabledNow) {
    Write-Ok '计划任务已启用；下次登录 Windows 时会自动启动宿主。'
} else {
    Write-Ok '计划任务已处于启用状态；下次登录 Windows 时会自动启动宿主。'
}

$issues = @(Get-TaskSettingIssues -Task $task)
if ($issues.Count -gt 0) {
    Write-Warn '任务设置与预期存在以下差异（不影响本次启动，但建议重新运行 安装.cmd 修复）：'
    foreach ($issue in $issues) { Write-Info ('  - ' + $issue) }
}

Write-Section '2/3 启动宿主'
$existing = @(Get-HostProcesses)
if ($existing.Count -gt 0) {
    Write-Ok ('宿主已经在运行（PID {0}），无需重复启动。' -f $existing[0].Id)
    Write-Info '宿主使用互斥量，同一会话只会存在一个实例。'
} else {
    try {
        Start-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
    } catch {
        Write-Fail ('启动计划任务失败：' + $_.Exception.Message)
        Write-Info '可在“任务计划程序”中手动运行 Win10WhiteFlashFix，或查看 查看状态.cmd。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }

    $hostProc = $null
    $deadline = (Get-Date).AddSeconds(12)
    do {
        Start-Sleep -Milliseconds 400
        $running = @(Get-HostProcesses)
        if ($running.Count -gt 0) {
            $hostProc = $running[0]
            break
        }
    } while ((Get-Date) -lt $deadline)

    if ($null -eq $hostProc) {
        Write-Fail '已发出启动指令，但 12 秒内没有检测到宿主进程 WhiteFlashFix.exe。'
        try {
            $info = Get-ScheduledTaskInfo -TaskName $script:TaskName -ErrorAction Stop
            Write-Info ('任务上次运行结果：0x{0:X}（{1}）' -f [int64]$info.LastTaskResult, $info.LastTaskResult)
        } catch { }
        Write-Info '请运行 查看状态.cmd 查看任务状态，或重启电脑后重试。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }

    Start-Sleep -Milliseconds 1500
    $finalProcs = @(Get-HostProcesses)
    if ($finalProcs.Count -eq 0) {
        Write-Fail '宿主启动后很快退出，启动未生效。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Write-Ok ('宿主已启动：WhiteFlashFix.exe（PID {0}）' -f $finalProcs[0].Id)
}

Write-Section '3/3 状态确认'
$hostNow = @(Get-HostProcesses)
if ($hostNow.Count -gt 0) {
    $proc = $hostNow[0]
    try {
        Write-Info ('工作集约 {0} MB；私有内存约 {1} MB；线程数 {2}' -f ([math]::Round($proc.WorkingSet64 / 1MB, 2)), ([math]::Round($proc.PrivateMemorySize64 / 1MB, 2)), (@($proc.Threads).Count))
    } catch { }
}
$taskNow = Get-TaskObject
if ($taskNow) {
    Write-Info ('计划任务状态：' + $taskNow.State + '（登录时自动启动）')
}
$holders = @(Get-HookHolders)
Write-Info '当前 Hook DLL 加载情况（数量随已打开的应用变化）：'
Write-HookHolderReport -Holders $holders

Write-Host ''
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Ok '修复已启用并正在运行。'
Write-Info '现在打开资源管理器或 Edge 即可；Explorer 不延迟，Edge 普通新窗口会先隐藏约 0.5 秒后再出现。'
Write-Info '只支持深色模式；浅色模式下不会隐藏窗口。'
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Exit-Script -Code 0 -NoPause:$NoPause
