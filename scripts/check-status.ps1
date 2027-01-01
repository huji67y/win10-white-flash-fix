#Requires -Version 5.1
<#
.SYNOPSIS
  查看 Windows 10 白闪修复（C++ 轻量版 v1.4）的运行状态。

.DESCRIPTION
  只读检查，不会修改计划任务、进程、注册表或文件，也不需要管理员权限。
  输出内容：
  - 系统与深色模式状态；
  - 计划任务 Win10WhiteFlashFix 的状态、账户、触发器和设置核对；
  - 宿主 WhiteFlashFix.exe 的 PID、工作集、私有内存、线程数；
  - 5 秒空闲 CPU 采样（宿主总 CPU 时间净增）；
  - 安装目录中 Hook DLL 的大小与 SHA256；
  - 通过 tasklist /m 统计加载当前版本 Hook DLL（WhiteFlashFixHook_v1.4.dll）的进程数量与列表。

  说明：加载进程数量会随当前打开的应用与登录阶段变化，不是固定值。
  非管理员运行时，个别进程的路径/模块信息可能不可见；本检查不需要管理员权限。

.PARAMETER CpuSampleSeconds
  CPU 空闲采样时长，默认 5 秒。

.PARAMETER NoPause
  结束后不等待回车，适合在已有终端或自动化脚本中调用。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-status.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\check-status.ps1 -NoPause

.NOTES
  退出码：
    0  任务运行中、宿主运行中、Hook DLL 文件存在（基本正常）
    1  未安装（没有任务、没有宿主、没有安装目录）
    2  已安装，但当前未处于正常运行状态（例如任务被禁用、宿主未运行、文件缺失或任务状态异常）
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 30)]
    [int]$CpuSampleSeconds = 5,
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'

$commonPath = Join-Path $PSScriptRoot '_common.ps1'
if (-not (Test-Path -LiteralPath $commonPath)) {
    Write-Host '[错误] 缺少 scripts\_common.ps1，发布包不完整。' -ForegroundColor Red
    exit 2
}
. $commonPath

function Get-SafeProcessPath {
    param([object]$Process)
    try {
        return $Process.Path
    } catch {
        return $null
    }
}

Write-Title $script:AppTitle
Write-Host '  状态检查（只读，不会修改系统）' -ForegroundColor DarkGray

# ---------------------------------------------------------------------------
# 基本信息
# ---------------------------------------------------------------------------
Write-Section '基本信息'
Write-Info ('检查时间：' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'))
$identityName = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$isAdmin = Test-IsAdmin
Write-Info ('当前用户：' + $identityName)
if ($isAdmin) {
    Write-Info '管理员权限：是'
} else {
    Write-Info '管理员权限：否（本检查不需要管理员；个别进程的路径或模块信息可能受限，必要时可在管理员 PowerShell 中重新运行）'
}

$osCaption = $null
$osVersion = $null
$osBuild = $null
try {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $osCaption = [string]$os.Caption
    $osVersion = [string]$os.Version
    $osBuild = [string]$os.BuildNumber
} catch {
    try {
        $osVersion = [System.Environment]::OSVersion.Version.ToString()
    } catch { }
}
if ($osCaption) {
    Write-Info ('操作系统：{0} {1}（Build {2}，{3} 位）' -f $osCaption, $osVersion, $osBuild, $(if ([Environment]::Is64BitOperatingSystem) { '64' } else { '32' }))
} elseif ($osVersion) {
    Write-Info ('操作系统版本：' + $osVersion)
}

$darkState = Get-DarkModeState
if ($null -eq $darkState.Value) {
    Write-Warn '深色模式：无法读取 AppsUseLightTheme（按浅色处理）；白闪隐藏只在深色模式下生效。'
} elseif ($darkState.IsDark) {
    Write-Info '深色模式：已开启（AppsUseLightTheme=0），白闪隐藏会生效。'
} else {
    Write-Warn ('深色模式：未开启（AppsUseLightTheme={0}）；白闪隐藏只在深色模式下生效，当前不会隐藏窗口。' -f $darkState.Value)
}

# ---------------------------------------------------------------------------
# 计划任务
# ---------------------------------------------------------------------------
Write-Section '计划任务'
$task = Get-TaskObject
$taskFound = ($null -ne $task)
$taskState = $null
$settingIssues = @()
if (-not $taskFound) {
    Write-Info ('未找到计划任务 {0}（可能尚未安装，或已经卸载）。' -f $script:TaskName)
} else {
    $taskState = [string]$task.State
    Write-Info ('任务名称：' + $script:TaskName)
    Write-Info ('任务状态：' + $taskState)
    try {
        if ($task.Principal) {
            Write-Info ('运行账户：' + [string]$task.Principal.UserId)
            Write-Info ('登录类型：' + [string]$task.Principal.LogonType + '；运行级别：' + [string]$task.Principal.RunLevel)
        }
        $triggers = @($task.Triggers)
        foreach ($trigger in $triggers) {
            if ($trigger.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger') {
                Write-Info ('登录触发器：' + $(if ([bool]$trigger.Enabled) { '已启用' } else { '未启用' }) + '，用户 ' + [string]$trigger.UserId)
            }
        }
        foreach ($action in @($task.Actions)) {
            Write-Info ('执行操作：' + [string]$action.Execute)
        }
    } catch {
        Write-Info ('读取任务主体/触发器时出错：' + $_.Exception.Message)
    }
    try {
        $info = Get-ScheduledTaskInfo -TaskName $script:TaskName -ErrorAction Stop
        $lastResult = [int64]$info.LastTaskResult
        $resultNote = ''
        if ($lastResult -eq 267009) { $resultNote = '，表示任务正在运行' }
        elseif ($lastResult -eq 0) { $resultNote = '，表示上次运行成功' }
        Write-Info ('上次运行时间：' + $info.LastRunTime)
        Write-Info ('上次运行结果：0x{0:X}（{1}{2}）' -f $lastResult, $lastResult, $resultNote)
    } catch {
        Write-Info '无法读取任务的上次运行信息（可能权限不足或任务计划服务异常）。'
    }

    $settingIssues = @(Get-TaskSettingIssues -Task $task)
    if ($settingIssues.Count -eq 0) {
        Write-Ok '任务关键设置核对通过（登录触发、Interactive、Highest、电池允许、不限时、失败重启 3 次/1 分钟、IgnoreNew）。'
    } else {
        Write-Warn ('任务设置与预期有 {0} 处差异：' -f $settingIssues.Count)
        foreach ($issue in $settingIssues) {
            Write-Info ('  - ' + $issue)
        }
        Write-Info '可运行 安装.cmd 重新注册任务以恢复标准设置。'
    }
}

# ---------------------------------------------------------------------------
# 宿主进程与 CPU 采样
# ---------------------------------------------------------------------------
Write-Section '宿主进程'
$hostProcs = @(Get-HostProcesses)
$hostFound = ($hostProcs.Count -gt 0)

if (-not $hostFound) {
    Write-Info '未检测到 WhiteFlashFix.exe 宿主进程。'
} else {
    foreach ($proc in $hostProcs) {
        $procPath = Get-SafeProcessPath -Process $proc
        Write-Info ('PID：{0}' -f $proc.Id)
        if ($procPath) {
            Write-Info ('可执行文件：' + $procPath)
        } else {
            Write-Info '可执行文件：无法读取路径（可能权限不足；当前用户不是管理员时属正常现象）'
        }
        try {
            Write-Info ('工作集（WS）：{0:F2} MB；私有内存（Private）：{1:F2} MB；线程数：{2}' -f ($proc.WorkingSet64 / 1MB), ($proc.PrivateMemorySize64 / 1MB), (@($proc.Threads).Count))
        } catch {
            Write-Info '无法读取内存或线程信息。'
        }
        try {
            Write-Info ('启动时间：' + $proc.StartTime)
        } catch { }
    }

    # 空闲 CPU 采样：宿主总 CPU 时间净增；采样期间只运行本只读检查脚本。
    Write-Host ''
    Write-Info ('正在进行 {0} 秒空闲 CPU 采样（期间不进行其他操作）...' -f $CpuSampleSeconds)
    $cpuBefore = @{}
    foreach ($proc in $hostProcs) {
        try {
            $cpuBefore[[int]$proc.Id] = $proc.TotalProcessorTime.TotalMilliseconds
        } catch { }
    }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Seconds $CpuSampleSeconds
    $stopwatch.Stop()
    $hostProcsAfter = @(Get-HostProcesses)
    $deltaMs = 0.0
    $matched = 0
    foreach ($proc in $hostProcsAfter) {
        $pidKey = [int]$proc.Id
        if ($cpuBefore.ContainsKey($pidKey)) {
            try {
                $nowMs = $proc.TotalProcessorTime.TotalMilliseconds
                $deltaMs += ($nowMs - $cpuBefore[$pidKey])
                $matched++
            } catch { }
        }
    }
    $elapsedMs = $stopwatch.Elapsed.TotalMilliseconds
    $singleCorePct = 0.0
    if ($elapsedMs -gt 0) { $singleCorePct = ($deltaMs / $elapsedMs) * 100.0 }
    Write-Info ('{0} 秒空闲 CPU 采样（实际 {1:F2} 秒）：宿主 CPU 时间净增 {2:F1} ms（占单核约 {3:F2}%）。' -f $CpuSampleSeconds, $stopwatch.Elapsed.TotalSeconds, $deltaMs, $singleCorePct)
    if ($matched -eq 0) {
        Write-Warn '采样期间未能匹配到宿主进程（可能已退出或被重启），本次 CPU 结果无效。'
    } elseif ($hostProcsAfter.Count -ne $hostProcs.Count) {
        Write-Warn '采样期间宿主进程数量发生变化，CPU 结果仅供参考。'
    }
    $hostProcs = $hostProcsAfter
}

# ---------------------------------------------------------------------------
# 安装文件
# ---------------------------------------------------------------------------
Write-Section '安装文件'
$dllExists = Test-Path -LiteralPath $script:InstalledDll -PathType Leaf
$exeExists = Test-Path -LiteralPath $script:InstalledExe -PathType Leaf
if ($exeExists) {
    try {
        $exeItem = Get-Item -LiteralPath $script:InstalledExe
        Write-Info ('WhiteFlashFix.exe：{0} 字节；SHA256 {1}' -f $exeItem.Length, (Get-FileSha256 -Path $script:InstalledExe))
    } catch {
        Write-Info 'WhiteFlashFix.exe：存在，但读取大小/哈希失败。'
    }
} else {
    Write-Warn ('未找到宿主程序：' + $script:InstalledExe)
}
if ($dllExists) {
    try {
        $dllItem = Get-Item -LiteralPath $script:InstalledDll
        Write-Info (($script:DllName + '：{0} 字节（约 {1:F1} KB）；SHA256 {2}') -f $dllItem.Length, ($dllItem.Length / 1KB), (Get-FileSha256 -Path $script:InstalledDll))
    } catch {
        Write-Info ($script:DllName + '：存在，但读取大小/哈希失败。')
    }
    $packageDll = Join-Path (Split-Path -Parent $PSScriptRoot) ('bin\' + $script:DllName)
    if (Test-Path -LiteralPath $packageDll -PathType Leaf) {
        $installedHash = Get-FileSha256 -Path $script:InstalledDll
        $packageHash = Get-FileSha256 -Path $packageDll
        if ($installedHash -and $packageHash) {
            if ($installedHash -eq $packageHash) {
                Write-Info ('与发布包 bin\' + $script:DllName + ' 的 SHA256 一致。')
            } else {
                Write-Warn '安装目录中的 DLL 与发布包 bin\ 中的 DLL 哈希不一致（可能自行编译过，或安装版本与包内版本不同）。'
            }
        }
    }
} else {
    Write-Warn ('未找到 Hook DLL：' + $script:InstalledDll)
}

# ---------------------------------------------------------------------------
# Hook DLL 加载进程
# ---------------------------------------------------------------------------
Write-Section 'Hook DLL 加载情况（tasklist /m）'
$holders = @(Get-HookHolders)
if ($holders.Count -eq 0) {
    Write-Info ('未检测到加载 ' + $script:DllName + ' 的进程。')
    if ($hostFound) {
        Write-Info '宿主已在运行；加载进程会在 Explorer/Edge 等 GUI 进程创建窗口或启动时出现，数量随应用变化。'
        Write-Info '若长时间为 0 且以管理员运行，请检查安全软件是否拦截了全局 CBT 钩子的 DLL 注入。'
    }
} else {
    Write-HookHolderReport -Holders $holders
    Write-Info '数量随当前打开的应用与登录阶段变化，不是固定值。'
    $explorerCount = @($holders | Where-Object { $_.Name -ieq 'explorer.exe' }).Count
    $edgeCount = @($holders | Where-Object { $_.Name -ieq 'msedge.exe' }).Count
    Write-Info ('其中 explorer.exe：{0} 个；msedge.exe：{1} 个。' -f $explorerCount, $edgeCount)
    if (-not $isAdmin) {
        Write-Info '提示：当前不是管理员；若列表比预期少，可能是权限限制。'
    }
}

# ---------------------------------------------------------------------------
# 结论
# ---------------------------------------------------------------------------
Write-Section '结论'
$installDirExists = Test-Path -LiteralPath $script:InstallDir -PathType Container
$installed = ($taskFound -or $hostFound -or $installDirExists -or $exeExists -or $dllExists)

if (-not $installed) {
    Write-Warn '未发现已安装的 C++ 轻量版（无任务、无宿主、无安装目录）。'
    Write-Info '如需安装，请运行 安装.cmd。'
    Exit-Script -Code 1 -NoPause:$NoPause
}

$reasons = @()
if (-not $taskFound) { $reasons += '计划任务 Win10WhiteFlashFix 不存在' }
elseif ($taskState -eq 'Disabled') { $reasons += '计划任务被禁用（可运行 启动修复.cmd）' }
elseif ($taskState -ne 'Running') { $reasons += ('计划任务状态为 ' + $taskState + '，不是 Running') }
if (-not $hostFound) { $reasons += '宿主进程 WhiteFlashFix.exe 未运行' }
if (-not $dllExists) { $reasons += ('安装目录缺少 ' + $script:DllName) }
if (-not $exeExists) { $reasons += '安装目录缺少 WhiteFlashFix.exe' }

if ($reasons.Count -eq 0) {
    Write-Ok ('运行正常：计划任务 Running，宿主 PID {0} 正在运行，Hook DLL 文件存在。' -f $hostProcs[0].Id)
    if ($holders.Count -eq 0) {
        Write-Info '尚未检测到加载进程：打开一次资源管理器或 Edge 新窗口即可触发注入；若一直为 0，请检查安全软件。'
    } elseif ($holders.Count -lt 5) {
        Write-Info ('当前加载进程数为 {0}；数量随已打开的应用变化（实测约 5–13 个：安静时 5 个，测试时 7–10 个，重启登录阶段 12–13 个）。' -f $holders.Count)
    }
    if ($darkState.Value -ne $null -and -not $darkState.IsDark) {
        Write-Warn '注意：系统当前为浅色模式，白闪隐藏不会生效（设计如此）。'
    }
    if ($settingIssues.Count -gt 0) {
        Write-Warn '任务设置与标准值存在差异，建议运行 安装.cmd 修复；详见上方“计划任务”一节。'
    }
    Exit-Script -Code 0 -NoPause:$NoPause
}

Write-Warn '已安装，但当前没有处于正常运行状态：'
foreach ($reason in $reasons) {
    Write-Info ('  - ' + $reason)
}
if (-not $taskFound -and ($installDirExists -or $exeExists -or $dllExists)) {
    Write-Info '安装目录或文件仍在，但任务缺失：可运行 安装.cmd 修复安装，或运行 卸载.cmd 清理残留。'
} elseif ($taskState -eq 'Disabled') {
    Write-Info '修复已停止。运行 启动修复.cmd 可重新启用并启动宿主。'
} elseif (-not $hostFound) {
    Write-Info '可运行 启动修复.cmd 重新启动宿主；若仍失败，请运行 安装.cmd 修复或重启电脑后重试。'
}
Exit-Script -Code 2 -NoPause:$NoPause
