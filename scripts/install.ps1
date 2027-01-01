#Requires -Version 5.1
<#
.SYNOPSIS
  安装或修复 Windows 10 白闪修复（C++ 轻量版 v1.4）。

.DESCRIPTION
  把发布包 bin\ 中的 WhiteFlashFix.exe 与 WhiteFlashFixHook_v1.4.dll 安装到
  C:\Program Files\Win10WhiteFlashFix，注册或更新登录计划任务 Win10WhiteFlashFix，
  启动宿主并验证。

  本脚本可以重复运行，是已安装版本的重新安装/修复入口：
   - 只停止旧的 WhiteFlashFix 宿主进程，不会结束 Explorer、Edge 或其他应用窗口；
   - 二进制相同则跳过复制；不同则尝试覆盖；
   - Hook DLL 使用带版本号的文件名（当前为 WhiteFlashFixHook_v1.4.dll）。
     从旧版本（v1.1–v1.3）升级时，新文件名未被旧进程加载，因此通常可以直接复制并启动新宿主，
     不需要为了替换旧版 Hook DLL 而重启。
     旧文件若仍被进程占用，会保留在安装目录，相关进程退出后可删除。
   - 若当前版本（v1.4）的同名 Hook DLL 正被已运行的 GUI 进程加载而无法覆盖，
     会把旧文件改名为 *.old-时间戳 后放入新文件（不结束任何用户进程），
     并且不会立即启动新宿主，而是提示重启 Windows（退出码 7）。
     同名 Hook DLL 的新旧版本同时注入同一进程可能导致 0xC0000409 崩溃。

.PARAMETER NoPause
  结束后不等待回车，适合在已有终端或自动化脚本中调用。

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\install.ps1 -NoPause

.NOTES
  需要管理员权限：脚本会自动请求 UAC 提升。
  退出码：
    0  安装/修复成功，宿主已验证在运行
    2  前置条件不满足（包文件缺失、不是 64 位系统等）
    3  无法停止旧的宿主进程
    4  二进制被占用且无法替换（会列出占用进程和处理建议）
    5  未获得管理员权限
    6  计划任务注册、设置核对或宿主启动/验证失败
    7  更新完成但需要重启 Windows（旧 Hook DLL 仍被进程占用，未立即启动新宿主）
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

$packageRoot = Split-Path -Parent $PSScriptRoot
$sourceDir = Join-Path $packageRoot 'bin'
$sourceExe = Join-Path $sourceDir $script:ExeName
$sourceDll = Join-Path $sourceDir $script:DllName

if (-not (Test-IsAdmin)) {
    $forward = @()
    if ($NoPause) { $forward += '-NoPause' }
    Request-Administrator -ScriptPath $PSCommandPath -ForwardArguments $forward -NoPause:$NoPause
}

# 复制单个文件；若目标被占用则改用“旧文件改名 + 放新文件”的方式，不结束任何进程。
function Install-PayloadFile {
    param(
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Label
    )

    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) {
        return [pscustomobject]@{ Status = 'failed'; OldPath = $null; Message = '源文件不存在' }
    }

    $sourceHash = Get-FileSha256 -Path $Source
    if (-not $sourceHash) {
        return [pscustomobject]@{ Status = 'failed'; OldPath = $null; Message = '无法读取源文件哈希' }
    }

    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        $destinationHash = Get-FileSha256 -Path $Destination
        if ($destinationHash -and ($destinationHash -eq $sourceHash)) {
            return [pscustomobject]@{ Status = 'same'; OldPath = $null; Message = '目标文件内容已一致，跳过复制' }
        }
    }

    $firstError = $null
    try {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
        $copiedHash = Get-FileSha256 -Path $Destination
        if ($copiedHash -and ($copiedHash -eq $sourceHash)) {
            return [pscustomobject]@{ Status = 'copied'; OldPath = $null; Message = '直接覆盖成功' }
        }
        $firstError = '复制后哈希校验不一致'
    } catch {
        $firstError = $_.Exception.Message
    }

    # 直接覆盖失败：旧文件很可能被已运行进程加载。先改名，再放入新文件。
    $oldPath = $null
    $renameError = $null
    if (Test-Path -LiteralPath $Destination -PathType Leaf) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $oldPath = $Destination + '.old-' + $stamp
        try {
            Move-Item -LiteralPath $Destination -Destination $oldPath -Force -ErrorAction Stop
        } catch {
            $renameError = $_.Exception.Message
            $oldPath = $null
        }
    }

    if ($renameError) {
        return [pscustomobject]@{
            Status  = 'failed'
            OldPath = $null
            Message = ('直接覆盖失败（{0}）；改名旧文件也失败（{1}）' -f $firstError, $renameError)
        }
    }

    try {
        Copy-Item -LiteralPath $Source -Destination $Destination -Force -ErrorAction Stop
        $copiedHash = Get-FileSha256 -Path $Destination
        if ($copiedHash -and ($copiedHash -eq $sourceHash)) {
            return [pscustomobject]@{
                Status  = 'copied'
                OldPath = $oldPath
                Message = '直接覆盖失败（文件正被加载），已把旧文件改名后放入新文件'
            }
        }
        $copyError = '改名旧文件后复制完成，但哈希校验不一致'
    } catch {
        $copyError = $_.Exception.Message
    }

    # 放新文件失败：尽力把旧文件改回原名，保持原状。
    if ($oldPath -and (Test-Path -LiteralPath $oldPath -PathType Leaf)) {
        try {
            Move-Item -LiteralPath $oldPath -Destination $Destination -Force -ErrorAction Stop
        } catch {
            # 回滚失败时保留 .old 文件，下面在提示里说明。
        }
    }

    return [pscustomobject]@{
        Status  = 'failed'
        OldPath = $oldPath
        Message = ('直接覆盖失败（{0}）；改名后复制新文件也失败（{1}）' -f $firstError, $copyError)
    }
}

function Show-InstallFailureHint {
    param([string]$Reason)

    Write-Fail $Reason
    $holders = @(Get-HookHolders)
    if ($holders.Count -gt 0) {
        Write-Host ''
        Write-Info ('当前正在加载 ' + $script:DllName + ' 的进程：')
        Write-HookHolderReport -Holders $holders
        Write-Info 'Hook DLL 被进程固定加载后，必须等这些进程退出（或重启电脑）才能覆盖/删除。'
        Write-Info '请关闭这些程序后重新运行 安装.cmd；如果其中有 Explorer/Edge，可关闭所有 Edge 窗口并重启资源管理器，或直接重启电脑后再试。'
    } else {
        Write-Info '可能是权限、安全软件拦截或磁盘问题。请确认以管理员身份运行，并查看安全软件拦截记录。'
    }
}

# ---------------------------------------------------------------------------
# 开始
# ---------------------------------------------------------------------------

Write-Title $script:AppTitle
Write-Host '  安装 / 修复' -ForegroundColor DarkGray
Write-Host ''

if (-not [Environment]::Is64BitOperatingSystem) {
    Write-Fail '本工具只提供 64 位（x64）版本，当前系统不是 64 位 Windows。'
    Exit-Script -Code 2 -NoPause:$NoPause
}

$missingFiles = @()
foreach ($required in @($sourceExe, $sourceDll)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        $missingFiles += $required
    }
}
if ($missingFiles.Count -gt 0) {
    Write-Fail '发布包的 bin\ 目录中缺少安装文件：'
    foreach ($item in $missingFiles) { Write-Info $item }
    Write-Info ('请确认在完整发布包中运行本脚本。若您是自己编译的版本，请把 source\build 下的 WhiteFlashFix.exe 与 ' + $script:DllName + ' 复制到 bin\ 后重试。')
    Exit-Script -Code 2 -NoPause:$NoPause
}

Write-Section '安装信息'
Write-Info ('发布包目录：' + $packageRoot)
Write-Info ('安装目录：  ' + $script:InstallDir)
Write-Info ('计划任务：  ' + $script:TaskName)
Write-Info ('当前用户：  ' + [System.Security.Principal.WindowsIdentity]::GetCurrent().Name)
Write-Info ('宿主程序：  {0}（{1:N0} 字节）' -f $sourceExe, (Get-Item -LiteralPath $sourceExe).Length)
Write-Info ('Hook DLL：  {0}（{1:N0} 字节）' -f $sourceDll, (Get-Item -LiteralPath $sourceDll).Length)
Write-Info '说明：安装只复制文件、注册计划任务并启动宿主；不会修改系统主题或注册表视觉设置。'

# 记录旧状态，替换失败时尽量恢复。
$oldTask = Get-TaskObject
$oldHostProcs = @(Get-HostProcesses)
$hostWasRunning = ($oldHostProcs.Count -gt 0)
$needsReboot = $false

Write-Section '1/5 停止旧宿主'
if ($oldHostProcs.Count -eq 0) {
    Write-Info '当前没有正在运行的 WhiteFlashFix 宿主，无需停止。'
} else {
    foreach ($proc in $oldHostProcs) {
        Write-Info ('停止旧宿主 WhiteFlashFix.exe（PID {0}）...' -f $proc.Id)
    }
    $stopped = Stop-HostProcess -TimeoutSeconds 8
    if (-not $stopped) {
        Write-Fail '无法停止旧的 WhiteFlashFix 宿主进程。请先在任务管理器中结束 WhiteFlashFix.exe，或重启电脑后重试。'
        Exit-Script -Code 3 -NoPause:$NoPause
    }
    Write-Ok '旧宿主已停止。'
}

# 等待任务状态从 Running 回落，避免立即覆盖注册失败。
if ($oldTask) {
    $deadline = (Get-Date).AddSeconds(8)
    do {
        Start-Sleep -Milliseconds 300
        $taskNow = Get-TaskObject
        if ($null -eq $taskNow) { break }
        if ([string]$taskNow.State -ne 'Running') { break }
    } while ((Get-Date) -lt $deadline)
}

Write-Section '2/5 复制二进制到安装目录'
try {
    if (-not (Test-Path -LiteralPath $script:InstallDir -PathType Container)) {
        New-Item -ItemType Directory -Path $script:InstallDir -Force -ErrorAction Stop | Out-Null
    }
} catch {
    Write-Fail ('无法创建安装目录 {0}：{1}' -f $script:InstallDir, $_.Exception.Message)
    Exit-Script -Code 2 -NoPause:$NoPause
}

$exeResult = Install-PayloadFile -Source $sourceExe -Destination $script:InstalledExe -Label '宿主程序'
if ($exeResult.Status -eq 'same') {
    Write-Ok ('WhiteFlashFix.exe：安装目录中已是相同文件，跳过复制。')
} elseif ($exeResult.Status -eq 'copied') {
    Write-Ok ('WhiteFlashFix.exe：{0}' -f $exeResult.Message)
} else {
    Show-InstallFailureHint -Reason ('无法更新 WhiteFlashFix.exe：' + $exeResult.Message)
    if ($hostWasRunning -and $oldTask) {
        Write-Info '安装未完成，正在尝试恢复旧版本运行...'
        try {
            Start-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
            Start-Sleep -Seconds 2
            if (@(Get-HostProcesses).Count -gt 0) {
                Write-Ok '已重新启动旧版本宿主（安装的改动未生效）。'
            } else {
                Write-Warn '尝试恢复旧版本宿主未成功，请运行 启动修复.cmd 或重新运行 安装.cmd。'
            }
        } catch {
            Write-Warn '尝试恢复旧版本宿主失败，请手动运行 启动修复.cmd。'
        }
    }
    Exit-Script -Code 4 -NoPause:$NoPause
}

$dllResult = Install-PayloadFile -Source $sourceDll -Destination $script:InstalledDll -Label 'Hook DLL'
if ($dllResult.Status -eq 'same') {
    Write-Ok ($script:DllName + '：安装目录中已是相同文件，跳过复制。')
} elseif ($dllResult.Status -eq 'copied') {
    Write-Ok (($script:DllName + '：{0}') -f $dllResult.Message)
    if ($dllResult.OldPath) {
        $needsReboot = $true
        Write-Warn ('旧 DLL 已改名为：' + $dllResult.OldPath)
        Write-Info '旧文件不会再被加载；它仍被已运行的 Explorer/Edge/其他 GUI 进程占用，等这些进程退出后即可删除。'
        Write-Info '检测到旧 DLL 仍被占用：为避免旧、新版本同时注入导致进程崩溃，本次不会立即启动新宿主。'
    }
} else {
    Show-InstallFailureHint -Reason ('无法更新 ' + $script:DllName + '：' + $dllResult.Message)
    if ($hostWasRunning -and $oldTask) {
        Write-Info '安装未完成，正在尝试恢复旧版本运行...'
        try {
            Start-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
            Start-Sleep -Seconds 2
            if (@(Get-HostProcesses).Count -gt 0) {
                Write-Ok '已重新启动旧版本宿主（安装的改动未生效）。'
            } else {
                Write-Warn '尝试恢复旧版本宿主未成功，请运行 启动修复.cmd 或重新运行 安装.cmd。'
            }
        } catch {
            Write-Warn '尝试恢复旧版本宿主失败，请手动运行 启动修复.cmd。'
        }
    }
    Exit-Script -Code 4 -NoPause:$NoPause
}

# 清理以前修复留下的 .old-* 文件；被占用的跳过，不影响使用。
# 只有当前版本 DllName 的 .old-* 被占用时，才视为需要重启的新旧同名风险；
# 旧版文件名及其 .old-* 与当前版本不同名，可以安全共存。
$staleFiles = @(Get-ChildItem -LiteralPath $script:InstallDir -Filter '*.old-*' -File -ErrorAction SilentlyContinue)
foreach ($stale in $staleFiles) {
    try {
        Remove-Item -LiteralPath $stale.FullName -Force -ErrorAction Stop
    } catch {
        if ($stale.Name.StartsWith($script:DllName + '.old-', [System.StringComparison]::OrdinalIgnoreCase)) {
            $needsReboot = $true
            Write-Warn ('当前版本的旧 Hook 副本仍被占用：' + $stale.Name + '（同名旧、新版本可能冲突，需要重启后再启动宿主）')
        } else {
            Write-Info ('旧版本副本仍被占用，暂时保留：' + $stale.Name + '（与当前版本不同名，不影响使用；相关进程退出后可删）')
        }
    }
}

# 尝试清理旧版文件名；被占用则保留，不影响当前版本启动。
foreach ($legacyDllName in $script:LegacyDllNames) {
    $legacyDllPath = Join-Path $script:InstallDir $legacyDllName
    if (Test-Path -LiteralPath $legacyDllPath -PathType Leaf) {
        try {
            Remove-Item -LiteralPath $legacyDllPath -Force -ErrorAction Stop
            Write-Info ('已清理旧版 Hook 文件：' + $legacyDllName)
        } catch {
            Write-Info ('旧版 Hook 文件仍被已运行进程占用，暂时保留：' + $legacyDllName + '（与当前版本不同名，不影响使用；相关进程退出或重启后可删，下次安装也会重试）')
        }
    }
}

Write-Section '3/5 注册 / 更新计划任务'
$currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$registerError = $null
try {
    $action = New-ScheduledTaskAction -Execute $script:InstalledExe
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $currentUser
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit ([TimeSpan]::Zero) `
        -RestartCount 3 `
        -RestartInterval (New-TimeSpan -Minutes 1)
    $principal = New-ScheduledTaskPrincipal -UserId $currentUser -LogonType Interactive -RunLevel Highest
    Register-ScheduledTask -TaskName $script:TaskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Principal $principal `
        -Description $script:TaskDescription `
        -Force `
        -ErrorAction Stop | Out-Null
} catch {
    $registerError = $_.Exception.Message
}

if ($registerError) {
    Write-Fail ('注册计划任务失败：' + $registerError)
    Write-Info '请确认以管理员身份运行、任务计划程序服务正常，然后重新运行 安装.cmd。'
    Exit-Script -Code 6 -NoPause:$NoPause
}

$task = Get-TaskObject
if ($null -eq $task) {
    Write-Fail '注册后未能读取到计划任务 Win10WhiteFlashFix。'
    Exit-Script -Code 6 -NoPause:$NoPause
}

$issues = @(Get-TaskSettingIssues -Task $task)
if ($issues.Count -gt 0) {
    Write-Fail '计划任务已注册，但设置核对未通过：'
    foreach ($issue in $issues) { Write-Info ('  - ' + $issue) }
    Write-Info '请重新运行 安装.cmd 以重新注册；如仍失败，请检查任务计划程序中的 Win10WhiteFlashFix。'
    Exit-Script -Code 6 -NoPause:$NoPause
}
Write-Ok '计划任务设置核对通过：当前用户登录触发、Interactive、Highest、电池允许、不限时、失败重启 3 次/1 分钟、MultipleInstances IgnoreNew。'

if ($needsReboot) {
    Write-Section '4/5 启动宿主（延后到重启后）'
    Write-Warn ('检测到当前版本的旧 Hook 副本仍被占用，或本次替换了仍被加载的 ' + $script:DllName + '。')
    Write-Info '为避免同名的旧、新版本 Hook DLL 同时注入同一进程而触发 0xC0000409 崩溃，本次不会立即启动新宿主。'
    Write-Info '新 DLL 与计划任务已经就位；计划任务保持启用，当前宿主未启动。'
    Write-Info '请保存工作并重启 Windows（或注销并重新登录，确保所有占用当前版本旧 DLL 的应用已退出）。'
    Write-Info '重启后新宿主会在登录时自动启动并加载新 DLL；随后运行 查看状态.cmd 验证。'
    Write-Info '在重启前请不要手动运行 启动修复.cmd，也不要在任务计划程序中手动“运行”Win10WhiteFlashFix。'
    Write-Host ''
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Write-Ok '文件与任务已更新；需要重启 Windows 后新版本才会开始工作。'
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Exit-Script -Code 7 -NoPause:$NoPause
}

Write-Section '4/5 启动宿主'
$startError = $null
try {
    Start-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
} catch {
    $startError = $_.Exception.Message
}
if ($startError) {
    Write-Fail ('启动计划任务失败：' + $startError)
    Write-Info '可尝试运行 启动修复.cmd，或在“任务计划程序”中手动运行 Win10WhiteFlashFix。'
    Exit-Script -Code 6 -NoPause:$NoPause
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
    Write-Info '请检查“任务计划程序”中 Win10WhiteFlashFix 的上次运行结果，或重启电脑后重试。'
    Exit-Script -Code 6 -NoPause:$NoPause
}

# 再等两秒，确认宿主不只是闪退。
Start-Sleep -Seconds 2
$finalProcs = @(Get-HostProcesses)
if ($finalProcs.Count -eq 0) {
    Write-Fail '宿主启动后很快退出，安装未生效。'
    Write-Info '请运行 查看状态.cmd 查看任务状态；若仍有旧版本文件占用，请重启电脑后重新运行 安装.cmd。'
    Exit-Script -Code 6 -NoPause:$NoPause
}
$hostProc = $finalProcs[0]

Write-Section '5/5 验证'
Write-Ok ('宿主正在运行：WhiteFlashFix.exe（PID {0}）' -f $hostProc.Id)
try {
    $wsMb = [math]::Round($hostProc.WorkingSet64 / 1MB, 2)
    $privateMb = [math]::Round($hostProc.PrivateMemorySize64 / 1MB, 2)
    $threadCount = @($hostProc.Threads).Count
    Write-Info ('工作集约 {0} MB；私有内存约 {1} MB；线程数 {2}' -f $wsMb, $privateMb, $threadCount)
} catch { }

$taskAfter = Get-TaskObject
if ($taskAfter) {
    Write-Info ('计划任务状态：' + $taskAfter.State)
}

Start-Sleep -Milliseconds 1200
$holders = @(Get-HookHolders)
Write-Info 'Hook DLL 加载情况（数量随当前打开的应用变化）：'
Write-HookHolderReport -Holders $holders
if ($holders.Count -eq 0) {
    Write-Warn '暂未检测到加载进程。宿主已运行；打开一次资源管理器或 Edge 新窗口后通常会自动注入。若一直为 0，请运行 查看状态.cmd 并检查安全软件是否拦截。'
}

Write-Host ''
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Write-Ok '安装 / 修复完成。'
Write-Info 'Explorer 不延迟、不隐藏窗口；Edge 普通新窗口会先隐藏约 0.5 秒再显示，这是避开首帧白闪的预期行为。'
Write-Info '若当前 Explorer/Edge 仍加载旧版本，请重启这些应用（或重新登录）后再验证。'
Write-Info '白闪修复只在深色模式下生效（设置 → 个性化 → 颜色 → 选择深色）。'
Write-Info '运行 查看状态.cmd 可随时检查任务、宿主、CPU 采样和 Hook DLL 加载情况。'
Write-Host ('=' * 68) -ForegroundColor DarkCyan
Exit-Script -Code 0 -NoPause:$NoPause
