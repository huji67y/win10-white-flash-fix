#Requires -Version 5.1
# Win10 白闪修复（C++ 轻量版 v1.4）公共函数库。
# 由 scripts\ 目录中的脚本通过点源方式加载，不单独运行。
# 兼容 Windows PowerShell 5.1；不依赖网络。

$script:AppTitle = 'Windows 10 白闪修复（C++ 轻量版 v1.4）'
$script:AppVersion = 'v1.4'
$script:TaskName = 'Win10WhiteFlashFix'
$script:ExeName = 'WhiteFlashFix.exe'
# Hook DLL 使用带版本号的文件名（当前为 v1.4）：旧版同名 DLL 仍被进程加载时，
# 新宿主可以用新文件名安全启动，不会再出现同名 DLL 新旧版本冲突。
$script:DllName = 'WhiteFlashFixHook_v1.4.dll'
$script:LegacyDllNames = @('WhiteFlashFixHook.dll', 'WhiteFlashFixHook_v1.2.dll', 'WhiteFlashFixHook_v1.2.1.dll', 'WhiteFlashFixHook_v1.3.dll')

if ($env:ProgramW6432) {
    $script:InstallDir = Join-Path $env:ProgramW6432 'Win10WhiteFlashFix'
} else {
    $script:InstallDir = Join-Path $env:ProgramFiles 'Win10WhiteFlashFix'
}
$script:InstalledExe = Join-Path $script:InstallDir $script:ExeName
$script:InstalledDll = Join-Path $script:InstallDir $script:DllName
$script:TaskDescription = 'Low-footprint native C++ fix for the Windows 10 Explorer and Edge white first frame, Explorer dark scrollbars, and Explorer startup-maximized ribbon timing.'

if ([string]::IsNullOrWhiteSpace($env:TEMP)) {
    $script:TempDir = [System.IO.Path]::GetTempPath()
} else {
    $script:TempDir = $env:TEMP
}
$script:UninstallLogPath = Join-Path $script:TempDir 'Win10WhiteFlashFix-uninstall.log'
$script:UninstallHelperPath = Join-Path $script:TempDir 'Win10WhiteFlashFix-uninstall.cmd'

# ---------------------------------------------------------------------------
# 控制台输出
# ---------------------------------------------------------------------------

function Write-Title {
    param([string]$Text)
    $line = '=' * 68
    Write-Host ''
    Write-Host $line -ForegroundColor DarkCyan
    Write-Host ('  ' + $Text) -ForegroundColor Cyan
    Write-Host $line -ForegroundColor DarkCyan
}

function Write-Section {
    param([string]$Text)
    Write-Host ''
    Write-Host ('--- ' + $Text + ' ---') -ForegroundColor Cyan
}

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host ('==> ' + $Text) -ForegroundColor Cyan
}

function Write-Info {
    param([string]$Text)
    Write-Host ('    ' + $Text)
}

function Write-Ok {
    param([string]$Text)
    Write-Host ('[正常] ' + $Text) -ForegroundColor Green
}

function Write-Warn {
    param([string]$Text)
    Write-Host ('[注意] ' + $Text) -ForegroundColor Yellow
}

function Write-Fail {
    param([string]$Text)
    Write-Host ('[错误] ' + $Text) -ForegroundColor Red
}

# ---------------------------------------------------------------------------
# 权限、交互与退出
# ---------------------------------------------------------------------------

function Test-IsAdmin {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-InteractiveConsole {
    try {
        if (-not [Environment]::UserInteractive) { return $false }
        if ([Console]::IsInputRedirected) { return $false }
        return $true
    } catch {
        return $false
    }
}

function Wait-BeforeExit {
    param([switch]$NoPause)
    if (-not $NoPause -and (Test-InteractiveConsole)) {
        Write-Host ''
        try {
            [void](Read-Host '按回车键退出')
        } catch {
            # 忽略：没有可交互的控制台时直接结束。
        }
    }
}

function Exit-Script {
    param(
        [int]$Code = 0,
        [switch]$NoPause
    )
    Wait-BeforeExit -NoPause:$NoPause
    exit $Code
}

# 非管理员时重新以管理员身份启动同一个脚本，并把参数原样转发。
# 子进程会自行决定是否暂停；本函数不会返回。
function Request-Administrator {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [string[]]$ForwardArguments = @(),
        [switch]$NoPause
    )
    Write-Info '当前不是管理员权限，正在请求提升（请在 UAC 窗口选择“是”）...'
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $ScriptPath + '"'))
    foreach ($item in $ForwardArguments) {
        if (-not [string]::IsNullOrWhiteSpace([string]$item)) {
            $argList += [string]$item
        }
    }
    try {
        $proc = Start-Process -FilePath $psExe -ArgumentList $argList -Verb RunAs -Wait -PassThru -ErrorAction Stop
        exit $proc.ExitCode
    } catch {
        Write-Fail '未能获得管理员权限（UAC 被取消，或系统策略禁止提升）。'
        Write-Info '可以右键对应的 .cmd 选择“以管理员身份运行”，或在管理员 PowerShell 中重试。'
        Wait-BeforeExit -NoPause:$NoPause
        exit 5
    }
}

# ---------------------------------------------------------------------------
# 宿主、Hook DLL 与文件
# ---------------------------------------------------------------------------

function Get-HostProcesses {
    return @(Get-Process -Name 'WhiteFlashFix' -ErrorAction SilentlyContinue)
}

function Stop-HostProcess {
    param([int]$TimeoutSeconds = 8)

    $procs = @(Get-Process -Name 'WhiteFlashFix' -ErrorAction SilentlyContinue)
    if ($procs.Count -eq 0) {
        return $true
    }

    foreach ($proc in $procs) {
        try {
            Stop-Process -Id $proc.Id -Force -ErrorAction Stop
        } catch {
            # 进程可能已自行退出；稍后统一复核。
        }
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    do {
        Start-Sleep -Milliseconds 250
        $left = @(Get-Process -Name 'WhiteFlashFix' -ErrorAction SilentlyContinue)
        if ($left.Count -eq 0) {
            return $true
        }
    } while ((Get-Date) -lt $deadline)

    return $false
}

# 通过 tasklist /m 统计加载 Hook DLL 的进程。
# 返回对象数组：Name、Id、Modules。没有匹配时返回空数组。
function Get-HookHolders {
    $holders = @()
    try {
        $lines = @(& tasklist.exe /m $script:DllName /fo csv /nh 2>$null)
    } catch {
        return $holders
    }

    foreach ($line in $lines) {
        $text = [string]$line
        if ([string]::IsNullOrWhiteSpace($text)) { continue }
        if (-not $text.StartsWith('"')) { continue }
        try {
            $obj = $text | ConvertFrom-Csv -Header 'ImageName', 'ProcessId', 'Modules'
            $holders += [pscustomobject]@{
                Name    = [string]$obj.ImageName
                Id      = [int]$obj.ProcessId
                Modules = [string]$obj.Modules
            }
        } catch {
            # 跳过无法解析的行。
        }
    }
    return $holders
}

function Write-HookHolderReport {
    param([object[]]$Holders)

    $list = @($Holders)
    if ($list.Count -eq 0) {
        Write-Info ('未检测到加载 ' + $script:DllName + ' 的进程。')
        return
    }

    $groups = @($list | Group-Object -Property Name | Sort-Object -Property Name)
    $parts = @()
    foreach ($group in $groups) {
        $parts += ('{0} x{1}' -f $group.Name, $group.Count)
    }
    Write-Info ('加载进程数：{0}（{1}）' -f $list.Count, ($parts -join '，'))
    foreach ($holder in $list) {
        Write-Info ('  - {0}（PID {1}）' -f $holder.Name, $holder.Id)
    }
}

function Get-FileSha256 {
    param([string]$Path)
    try {
        return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
    } catch {
        return $null
    }
}

# ---------------------------------------------------------------------------
# 计划任务与系统状态
# ---------------------------------------------------------------------------

function Get-TaskObject {
    try {
        return Get-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop
    } catch {
        return $null
    }
}

# 核对任务关键设置是否与已验证的 XML 一致；返回差异说明数组（空数组表示全部通过）。
function Get-TaskSettingIssues {
    param([object]$Task)

    $issues = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Task) {
        $issues.Add('未找到计划任务')
        return $issues.ToArray()
    }

    try {
        $actions = @($Task.Actions)
        if ($actions.Count -ne 1) {
            $issues.Add('任务操作数量不是 1')
        } elseif ([string]$actions[0].Execute -ne $script:InstalledExe) {
            $issues.Add('任务操作不是安装目录中的 WhiteFlashFix.exe')
        }

        $principal = $Task.Principal
        if ($null -eq $principal) {
            $issues.Add('缺少任务主体信息')
        } else {
            if ([string]$principal.RunLevel -ne 'Highest') {
                $issues.Add('运行级别不是 Highest')
            }
            if ([string]$principal.LogonType -ne 'Interactive') {
                $issues.Add('登录类型不是 Interactive')
            }
        }

        $triggers = @($Task.Triggers)
        $logonTriggers = @($triggers | Where-Object { $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger' })
        if ($logonTriggers.Count -ne 1) {
            $issues.Add('登录触发器缺失或数量不为 1')
        } elseif (-not [bool]$logonTriggers[0].Enabled) {
            $issues.Add('登录触发器未启用')
        }

        $settings = $Task.Settings
        if ($null -eq $settings) {
            $issues.Add('缺少任务设置')
        } else {
            if (-not [bool]$settings.Enabled) {
                $issues.Add('计划任务被禁用')
            }
            if ([bool]$settings.DisallowStartIfOnBatteries) {
                $issues.Add('电池供电时禁止启动，应为允许')
            }
            if ([bool]$settings.StopIfGoingOnBatteries) {
                $issues.Add('切换到电池时停止，应为不停止')
            }
            if ([string]$settings.ExecutionTimeLimit -ne 'PT0S') {
                $issues.Add('执行时限不是 0（PT0S）')
            }
            if ([string]$settings.MultipleInstances -ne 'IgnoreNew') {
                $issues.Add('多实例策略不是 IgnoreNew')
            }
            if ([int]$settings.RestartCount -ne 3) {
                $issues.Add('失败重启次数不是 3')
            }
            if ([string]$settings.RestartInterval -ne 'PT1M') {
                $issues.Add('失败重启间隔不是 1 分钟（PT1M）')
            }
            if (-not [bool]$settings.StartWhenAvailable) {
                $issues.Add('StartWhenAvailable 未启用')
            }
        }
    } catch {
        $issues.Add('读取任务设置时出错：' + $_.Exception.Message)
    }

    return $issues.ToArray()
}

function Get-DarkModeState {
    $value = 1
    try {
        $item = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name 'AppsUseLightTheme' -ErrorAction Stop
        $value = [int]$item.AppsUseLightTheme
    } catch {
        return [pscustomobject]@{ IsDark = $false; Value = $null }
    }
    return [pscustomobject]@{ IsDark = ($value -eq 0); Value = $value }
}
