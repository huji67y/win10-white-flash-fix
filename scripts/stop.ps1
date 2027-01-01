#Requires -Version 5.1
<#
.SYNOPSIS
  停止修复：停止宿主并禁用计划任务 Win10WhiteFlashFix。

.DESCRIPTION
  - 禁用计划任务：下次登录时不会自动启动宿主；
  - 停止 WhiteFlashFix 宿主进程并等待退出；
  - 不会关闭 Explorer、Edge 或其他应用窗口，也不会删除安装目录。

  重要：停止宿主不会从已经运行的进程中卸载被 PIN 的 Hook DLL。
  已经打开的 Explorer/Edge 等进程会继续保留 DLL，直到它们退出。
  要让 Explorer/Edge 完全恢复原生行为（包括不再使用已加载的滚动条主题处理），
  请在停止后关闭所有 Edge 窗口并重启资源管理器，或注销/重启 Windows。

.PARAMETER NoPause
  结束后不等待回车。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\stop.ps1

.NOTES
  需要管理员权限：脚本会自动请求 UAC 提升。
  退出码：
    0  已停止并禁用（或本来就没有运行）
    2  前置条件/内部错误
    3  禁用任务失败，或无法停止宿主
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
Write-Host '  停止修复（禁用登录自启动并停止宿主）' -ForegroundColor DarkGray
Write-Host ''

Write-Section '停止说明'
Write-Info '停止后，新建 Explorer / Edge 窗口的白闪隐藏不再生效；计划任务保持禁用，直到重新运行 启动修复.cmd。'
Write-Info '本脚本不会关闭 Explorer、Edge 或其他应用，也不会删除安装目录。'
Write-Info 'Hook DLL 会被已运行的进程固定加载，停止宿主不会把它从这些进程中卸载。'

# ---------------------------------------------------------------------------
# 1. 禁用计划任务
# ---------------------------------------------------------------------------
Write-Section '1/3 禁用计划任务'
$task = Get-TaskObject
if ($null -eq $task) {
    Write-Info ('计划任务 {0} 不存在（可能尚未安装或已卸载）。' -f $script:TaskName)
} else {
    Write-Info ('当前任务状态：' + $task.State)
    if ([string]$task.State -eq 'Disabled') {
        Write-Ok '计划任务已经是禁用状态，跳过。'
    } else {
        try {
            Disable-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop | Out-Null
        } catch {
            Write-Fail ('禁用计划任务失败：' + $_.Exception.Message)
            Write-Info '请以管理员身份重试，或在“任务计划程序”中手动禁用 Win10WhiteFlashFix。'
            Exit-Script -Code 3 -NoPause:$NoPause
        }
        Start-Sleep -Milliseconds 600
        $taskAfter = Get-TaskObject
        if ($null -eq $taskAfter) {
            Write-Fail '禁用后无法读取计划任务 Win10WhiteFlashFix。'
            Exit-Script -Code 3 -NoPause:$NoPause
        }
        if ([string]$taskAfter.State -ne 'Disabled') {
            Write-Warn ('计划任务当前状态为 {0}，尚未变为 Disabled；宿主停止后通常会变为 Disabled。' -f $taskAfter.State)
        } else {
            Write-Ok '计划任务已禁用；下次登录时不会自动启动宿主。'
        }
    }
}

# ---------------------------------------------------------------------------
# 2. 停止宿主
# ---------------------------------------------------------------------------
Write-Section '2/3 停止宿主'
$hostProcs = @(Get-HostProcesses)
if ($hostProcs.Count -eq 0) {
    Write-Info '当前没有正在运行的 WhiteFlashFix 宿主，无需停止。'
} else {
    foreach ($proc in $hostProcs) {
        Write-Info ('停止宿主 WhiteFlashFix.exe（PID {0}）...' -f $proc.Id)
    }
    $stopped = Stop-HostProcess -TimeoutSeconds 8
    if (-not $stopped) {
        Write-Fail '无法停止 WhiteFlashFix 宿主进程。请重启电脑后重试，或在任务管理器中结束 WhiteFlashFix.exe。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Write-Ok '宿主已停止，并已确认 WhiteFlashFix.exe 不再运行。'
}

# ---------------------------------------------------------------------------
# 3. 状态确认与 pinned DLL 说明
# ---------------------------------------------------------------------------
Write-Section '3/3 状态确认'
$taskNow = Get-TaskObject
if ($taskNow) {
    Write-Info ('计划任务状态：' + $taskNow.State)
    if ([string]$taskNow.State -ne 'Disabled') {
        Write-Warn '计划任务未显示为 Disabled，请运行 查看状态.cmd 进一步检查。'
    }
} else {
    Write-Info '计划任务不存在。'
}
$hostNow = @(Get-HostProcesses)
Write-Info ('当前宿主进程数：' + $hostNow.Count)

$holders = @(Get-HookHolders)
Write-Info ('当前仍加载 ' + $script:DllName + ' 的进程（数量随已打开的应用变化）：')
Write-HookHolderReport -Holders $holders

Write-Host ''
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Ok '修复已停止：宿主不再运行，计划任务已禁用（或本来就不存在）。'
Write-Info '重要：停止宿主不会从已运行的 Explorer / Edge 等进程中卸载被 PIN 的 Hook DLL。'
Write-Info '这些进程会保留 DLL 直到退出；其中 Explorer 已建立的主题钩子与窗口子类也会保留到 Explorer 重启。'
Write-Info '如需让 Explorer / Edge 完全恢复原生行为：关闭所有 Edge 窗口，并在任务管理器中重启“Windows 资源管理器”（或注销/重启 Windows）。'
Write-Info '重新启用请运行 启动修复.cmd；彻底移除请运行 卸载.cmd。'
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Exit-Script -Code 0 -NoPause:$NoPause
