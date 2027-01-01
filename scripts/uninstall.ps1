#Requires -Version 5.1
<#
.SYNOPSIS
  卸载 Windows 10 白闪修复（C++ 轻量版 v1.4）。

.DESCRIPTION
  卸载流程：
  1. 停用并删除计划任务 Win10WhiteFlashFix；
  2. 停止宿主 WhiteFlashFix.exe 并等待退出；
  3. 列出仍加载当前版本 Hook DLL（WhiteFlashFixHook_v1.4.dll）的进程并说明“DLL 会被已运行进程固定，直到它们退出”；
  4. 只有在用户明确同意（交互输入 Y，或显式指定 -RestartShells / -Force）时，
     才关闭所有 Edge 窗口并重启资源管理器，以释放它们占用的 Hook DLL；
     脚本绝不会在未确认的情况下关闭窗口，也不会结束其他应用；
  5. 尝试删除安装目录。若因当前 PowerShell 自身或其他进程占用而失败，
     会启动一个隐藏的独立 cmd.exe 清理助手：它等待当前 PowerShell 退出后
     删除安装目录，并把结果写入 %TEMP%\Win10WhiteFlashFix-uninstall.log。
     清理助手只会删除 C:\Program Files\Win10WhiteFlashFix，不会删除发布包。

  若在清理助手重试结束后 Explorer、Edge 或其他应用仍然占用 DLL，
  请关闭相应应用后重新运行 卸载.cmd，或注销/重启 Windows 后再运行 卸载.cmd。

.PARAMETER RestartShells
  明确同意关闭所有 Edge 窗口并重启资源管理器。无需再交互确认。
  注意：会关闭全部 Edge 窗口和资源管理器窗口，未保存的网页内容可能丢失；
  不会结束其他应用。

.PARAMETER Force
  非交互模式：跳过确认，视同同意 -RestartShells。
  不会结束 Explorer/Edge 之外的应用，也不代表能立即删完被占用的文件。

.PARAMETER NoPause
  不等待回车。与后台清理助手配合时，本窗口会更快关闭。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\uninstall.ps1 -RestartShells

.NOTES
  需要管理员权限：脚本会自动请求 UAC 提升。
  退出码：
    0  卸载流程完成（目录已删除，或已启动后台清理助手在窗口关闭后删除；以后台日志为准）
    1  未预期的错误
    2  前置条件/内部错误
    3  删除计划任务或停止宿主失败
    4  安装目录仍存在且无法启动后台清理助手，需要手动处理
    5  未获得管理员权限
#>
[CmdletBinding()]
param(
    [switch]$RestartShells,
    [switch]$Force,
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
    if ($RestartShells) { $forward += '-RestartShells' }
    if ($Force) { $forward += '-Force' }
    if ($NoPause) { $forward += '-NoPause' }
    Request-Administrator -ScriptPath $PSCommandPath -ForwardArguments $forward -NoPause:$NoPause
}

function Wait-CleanupCountdown {
    param(
        [int]$Seconds = 8,
        [switch]$NoPause
    )
    if ($NoPause) { return }
    if (-not (Test-InteractiveConsole)) {
        Start-Sleep -Seconds 2
        return
    }
    for ($remaining = $Seconds; $remaining -ge 1; $remaining--) {
        Write-Host ('    {0} 秒后自动关闭本窗口；清理助手会等待本窗口退出后再删除安装目录。' -f $remaining) -ForegroundColor DarkGray
        Start-Sleep -Seconds 1
    }
}

function Start-UninstallCleanupHelper {
    param(
        [string]$TargetDir,
        [int]$ParentProcessId
    )

    $helperTemplate = @'
@echo off
setlocal EnableExtensions
set "TARGET=__TARGET__"
set "PARENTPID=__PARENTPID__"
set "LOGFILE=%TEMP%\Win10WhiteFlashFix-uninstall.log"
set "WAITED=0"
set "TRIES=0"
>>"%LOGFILE%" echo [%DATE% %TIME%] cleanup helper started. target="%TARGET%" parentPid=%PARENTPID%

:waitparent
if not exist "%TARGET%" goto success
set /a WAITED+=1
tasklist /fi "PID eq %PARENTPID%" /nh 2>nul | findstr /c:"%PARENTPID%" >nul
if errorlevel 1 goto delete
if %WAITED% GEQ 15 goto delete
ping -n 2 127.0.0.1 >nul
goto waitparent

:delete
set /a TRIES+=1
if exist "%TARGET%" rd /s /q "%TARGET%" >nul 2>&1
if not exist "%TARGET%" goto success
if %TRIES% GEQ 20 goto failed
ping -n 2 127.0.0.1 >nul
goto delete

:success
>>"%LOGFILE%" echo [%DATE% %TIME%] SUCCESS: install directory removed. parentWaitLoops=%WAITED% deleteTries=%TRIES%
(goto) 2>nul & del "%~f0"
exit /b 0

:failed
>>"%LOGFILE%" echo [%DATE% %TIME%] FAILED: install directory still exists after %TRIES% delete attempts; parentWaitLoops=%WAITED%.
>>"%LOGFILE%" echo Holders of __DLLNAME__:
tasklist /m __DLLNAME__ >>"%LOGFILE%" 2>&1
>>"%LOGFILE%" echo If explorer.exe, msedge.exe, powershell.exe, or other GUI apps are listed, close them and run uninstall.cmd again, or sign out / restart Windows and run uninstall.cmd again.
>>"%LOGFILE%" echo The scheduled task is already removed and the host is stopped; after a restart the DLL will not be loaded again.
(goto) 2>nul & del "%~f0"
exit /b 1
'@

    $helperText = $helperTemplate.Replace('__TARGET__', $TargetDir).Replace('__PARENTPID__', [string]$ParentProcessId).Replace('__DLLNAME__', $script:DllName)
    $helperDir = Split-Path -Parent $script:UninstallHelperPath
    if (-not (Test-Path -LiteralPath $helperDir -PathType Container)) {
        New-Item -ItemType Directory -Path $helperDir -Force -ErrorAction Stop | Out-Null
    }
    [System.IO.File]::WriteAllText($script:UninstallHelperPath, $helperText, [System.Text.Encoding]::ASCII)

    $cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe'
    Start-Process -FilePath $cmdExe -ArgumentList @('/d', '/c', ('"' + $script:UninstallHelperPath + '"')) -WindowStyle Hidden -ErrorAction Stop | Out-Null
}

function Show-ManualCleanupHint {
    Write-Host ''
    Write-Info '任务已经删除、宿主已经停止；重启后 Hook DLL 不会被再次加载。'
    Write-Info '剩余步骤（任选其一）：'
    Write-Info ('  1. 关闭仍在加载 ' + $script:DllName + '（以及可能残留的旧版 ' + ($script:LegacyDllNames -join '、') + '）的应用（包括资源管理器/Edge/其他 GUI 应用），然后重新运行 卸载.cmd；')
    Write-Info '  2. 注销或重启 Windows，再运行一次 卸载.cmd，即可删除安装目录。'
    Write-Info ('安装目录位置：' + $script:InstallDir)
}

# ---------------------------------------------------------------------------
# 开始
# ---------------------------------------------------------------------------

Write-Title $script:AppTitle
Write-Host '  卸载' -ForegroundColor DarkGray
Write-Host ''

Write-Section '卸载说明'
Write-Info 'Hook DLL 会被加载它的进程“固定（PIN）”在内存中。停止宿主后，已经运行的程序仍会保留该 DLL，'
Write-Info '直到这些进程退出。因此脚本需要先停止宿主，再视情况关闭 Edge/重启资源管理器，最后删除文件。'
Write-Info '脚本不会在未经确认的情况下关闭任何窗口，也不会结束其他应用。'
Write-Info '脚本会自动请求管理员权限；不需要联网。'

$task = Get-TaskObject
$hostProcs = @(Get-HostProcesses)
$dirExists = Test-Path -LiteralPath $script:InstallDir -PathType Container

if (($null -eq $task) -and ($hostProcs.Count -eq 0) -and (-not $dirExists)) {
    Write-Section '检查结果'
    Write-Ok '没有发现已安装的计划任务、宿主进程或安装目录，无需卸载（可能已经卸载）。'
    Write-Info ('安装目录：' + $script:InstallDir + '（不存在）')
    Write-Info ('计划任务：' + $script:TaskName + '（不存在）')
    Exit-Script -Code 0 -NoPause:$NoPause
}

# 步骤 1：停用并删除计划任务
Write-Section '1/5 停用并删除计划任务'
if ($null -eq $task) {
    Write-Info ('计划任务 {0} 不存在，跳过。' -f $script:TaskName)
} else {
    Write-Info ('当前任务状态：' + $task.State)
    try {
        Disable-ScheduledTask -TaskName $script:TaskName -ErrorAction SilentlyContinue | Out-Null
    } catch {
        # 任务若正在运行或被锁定，停用可能失败；下面仍会尝试删除并停止宿主。
    }
    try {
        Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop
    } catch {
        Write-Fail ('删除计划任务失败：' + $_.Exception.Message)
        Write-Info '请确认以管理员身份运行；也可在“任务计划程序”中手动删除 Win10WhiteFlashFix 后重试。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Start-Sleep -Milliseconds 500
    if ($null -ne (Get-TaskObject)) {
        Write-Fail '删除后仍能读取到计划任务 Win10WhiteFlashFix，卸载未完成。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Write-Ok '计划任务 Win10WhiteFlashFix 已删除；下次登录不会再自动启动宿主。'
}

# 步骤 2：停止宿主并等待退出
Write-Section '2/5 停止宿主并等待退出'
$runningHosts = @(Get-HostProcesses)
if ($runningHosts.Count -eq 0) {
    Write-Info '当前没有正在运行的 WhiteFlashFix 宿主。'
} else {
    foreach ($proc in $runningHosts) {
        Write-Info ('停止宿主 WhiteFlashFix.exe（PID {0}）...' -f $proc.Id)
    }
    $stopped = Stop-HostProcess -TimeoutSeconds 8
    if (-not $stopped) {
        Write-Fail '无法停止 WhiteFlashFix 宿主进程，卸载未完成。请重启电脑后重试，或手动结束 WhiteFlashFix.exe。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Write-Ok '宿主已停止，并已确认 WhiteFlashFix.exe 不再运行。之后新开的窗口不会再被隐藏。'
}

# 步骤 3：查看占用并征求对 Explorer/Edge 的处理意见
Write-Section '3/5 查看仍占用 Hook DLL 的进程'
Write-Info 'Hook DLL 被固定加载在已运行进程中；任务删除和宿主停止不会把它从这些进程卸载。'
$holders = @(Get-HookHolders)
Write-HookHolderReport -Holders $holders
if ($holders.Count -eq 0) {
    Write-Info ('当前没有加载 ' + $script:DllName + ' 的进程。')
}

$doShells = $false
if ($Force -or $RestartShells) {
    $doShells = $true
    Write-Info '已指定 -RestartShells 或 -Force：将关闭所有 Edge 窗口并重启资源管理器（不会结束其他应用）。'
} elseif (Test-InteractiveConsole) {
    Write-Host ''
    Write-Host '  是否现在由脚本关闭所有 Edge 窗口并重启资源管理器，以释放它们加载的 Hook DLL？' -ForegroundColor Yellow
    Write-Info '输入 Y：关闭全部 Edge 窗口（未保存的网页内容可能丢失，Edge 下次启动可能提示恢复页面），并重启资源管理器（全部资源管理器窗口会关闭，任务栏会短暂消失后恢复）。'
    Write-Info '输入 N：不关闭任何窗口；随后可能需要在关闭相关应用或重启电脑后再运行一次 卸载.cmd。'
    try {
        $answer = Read-Host '  输入 Y 回车确认；直接回车或输入 N 跳过 [y/N]'
    } catch {
        $answer = 'n'
    }
    if ([string]$answer -match '^(y|yes|是)$') {
        $doShells = $true
    }
} else {
    Write-Info '当前不是交互式控制台，且未指定 -RestartShells / -Force：不会关闭 Explorer 或 Edge。'
}

# 步骤 4：在明确同意后关闭 Edge、重启资源管理器
Write-Section '4/5 释放 Explorer / Edge 占用的 Hook DLL'
if (-not $doShells) {
    Write-Info '未获得关闭窗口的同意，跳过关闭 Edge / 重启资源管理器。'
    if ($holders.Count -eq 0) {
        Write-Info '当前已没有加载进程，可以继续删除安装目录。'
    } else {
        Write-Info '仍在加载 Hook DLL 的进程中可能包括当前 PowerShell 自身、Explorer、Edge 或其他应用；'
        Write-Info '它们退出前无法删除安装目录中的 DLL。'
    }
} else {
    # 4.1 关闭所有 Edge 进程：先尝试正常关闭窗口，再结束剩余的后台进程。
    $edgeProcs = @(Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
    if ($edgeProcs.Count -eq 0) {
        Write-Info '当前没有 Edge 进程，无需关闭。'
    } else {
        Write-Info ('正在关闭 Edge（当前 {0} 个 msedge 进程）...' -f $edgeProcs.Count)
        foreach ($proc in $edgeProcs) {
            try {
                if ($proc.MainWindowHandle -ne [IntPtr]::Zero) {
                    [void]$proc.CloseMainWindow()
                }
            } catch { }
        }
        Start-Sleep -Milliseconds 2500
        $edgeLeft = @(Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
        foreach ($proc in $edgeLeft) {
            try {
                Stop-Process -Id $proc.Id -Force -ErrorAction Stop
            } catch { }
        }
        Start-Sleep -Milliseconds 1000
        $edgeStill = @(Get-Process -Name 'msedge' -ErrorAction SilentlyContinue)
        if ($edgeStill.Count -gt 0) {
            Write-Warn ('仍有 {0} 个 msedge 进程未退出，它们可能继续占用 Hook DLL。' -f $edgeStill.Count)
        } else {
            Write-Ok 'Edge 进程已全部退出（下次启动可能提示恢复页面）。'
        }
    }

    # 4.2 重启资源管理器：关闭全部旧 explorer.exe，等待系统自动重启；必要时手动拉起。
    Write-Info '正在重启资源管理器（全部资源管理器窗口会关闭）...'
    $explorers = @(Get-Process -Name 'explorer' -ErrorAction SilentlyContinue)
    foreach ($proc in $explorers) {
        try {
            Stop-Process -Id $proc.Id -Force -ErrorAction Stop
        } catch { }
    }
    Start-Sleep -Milliseconds 2000
    $newExplorers = @(Get-Process -Name 'explorer' -ErrorAction SilentlyContinue)
    if ($newExplorers.Count -eq 0) {
        try {
            Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ErrorAction Stop | Out-Null
        } catch { }
        Start-Sleep -Milliseconds 2500
    } else {
        Start-Sleep -Milliseconds 800
    }
    $checkExplorers = @(Get-Process -Name 'explorer' -ErrorAction SilentlyContinue)
    if ($checkExplorers.Count -gt 0) {
        Write-Ok '资源管理器已重新启动。'
    } else {
        Write-Warn '未检测到新的 explorer.exe；请按 Win+E 或重新登录以恢复桌面。'
    }

    Start-Sleep -Milliseconds 1200
    Write-Info '释放操作后重新统计加载 Hook DLL 的进程：'
    $holders = @(Get-HookHolders)
    Write-HookHolderReport -Holders $holders
    if ($holders.Count -gt 0) {
        Write-Info '提示：当前 PowerShell 控制台本身、其他已打开的 GUI 应用也可能加载了 Hook DLL；它们退出前安装目录中的 DLL 仍会被占用。'
    }
}

# 步骤 5：尝试立即删除安装目录；失败则交给隐藏的 cmd 清理助手。
Write-Section '5/5 删除安装目录'
$removeError = $null
$targetExists = Test-Path -LiteralPath $script:InstallDir -PathType Container

if (-not $targetExists) {
    Write-Info '安装目录已不存在，无需删除。'
} else {
    try {
        Remove-Item -LiteralPath $script:InstallDir -Recurse -Force -ErrorAction Stop
    } catch {
        $removeError = $_.Exception.Message
    }
    Start-Sleep -Milliseconds 400
    $targetExists = Test-Path -LiteralPath $script:InstallDir -PathType Container
}

if (-not $targetExists) {
    Write-Ok '安装目录已删除。'
    Write-Host ''
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Write-Ok '卸载完成：计划任务已删除、宿主已停止、安装目录已删除。'
    Write-Info '已运行的其他进程中的 Hook DLL 会随这些进程退出而自然释放，无需额外处理；重启后不会再次加载。'
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Exit-Script -Code 0 -NoPause:$NoPause
}

if ($removeError) {
    Write-Info ('立即删除失败：' + $removeError)
} else {
    Write-Info '立即删除后安装目录仍然存在（部分文件被占用）。'
}
Write-Info '这通常是因为运行本脚本的 PowerShell 控制台及其 conhost，或 Explorer、Edge、其他已打开的应用仍加载着 Hook DLL。'
$holdersNow = @(Get-HookHolders)
Write-HookHolderReport -Holders $holdersNow

$helperStarted = $false
$helperError = $null
try {
    Start-UninstallCleanupHelper -TargetDir $script:InstallDir -ParentProcessId $PID
    $helperStarted = $true
} catch {
    $helperError = $_.Exception.Message
}

if (-not $helperStarted) {
    Write-Fail ('无法启动后台清理助手：' + $helperError)
    Show-ManualCleanupHint
    Exit-Script -Code 4 -NoPause:$NoPause
}

Write-Ok '已启动隐藏的独立 cmd.exe 清理助手。'
Write-Info ('清理日志：' + $script:UninstallLogPath)
Write-Info '清理助手只删除安装目录 C:\Program Files\Win10WhiteFlashFix，不会删除本发布包。'
Write-Info '本 PowerShell 窗口退出后，清理助手会重试删除安装目录；正常情况下会在窗口关闭后 1–3 秒内完成。'
Write-Info '若 Explorer、Edge 或其他应用仍占用 Hook DLL，清理助手会重试约 20 秒；仍失败时会把占用进程写入日志。'
Write-Info '此时请关闭日志中列出的应用后重新运行 卸载.cmd，或者注销/重启 Windows 后再运行一次 卸载.cmd。'
Write-Info '任务已经删除、宿主已经停止，重启后 Hook DLL 不会被再次加载。'
Write-Host ''
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Ok '卸载流程已执行：计划任务已删除、宿主已停止；安装目录的最终删除由后台清理助手完成。'
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Host ''
Write-Info '即将关闭本窗口，以便清理助手开始删除文件。'
Wait-CleanupCountdown -Seconds 8 -NoPause:$NoPause
exit 0
