# _claude-transport.ps1 - Claude Code transport for the AgentOps v5 Claude mirror orchestrator.
# Dot-sourced by claude-orch-tick.ps1, claude-orch-run.ps1 and claude-worker-host.ps1.
#
# It replaces exactly the Antigravity surface that scripts\orch-tick.ps1 uses, and nothing else:
#   ListConversations              -> Get-ClaudeSessions     (registry of workers this mirror launched)
#   GetConversation                -> Get-ClaudeSession
#   CreateConversation             -> New-ClaudeSession      (headless `claude -p`, fresh context, returns at once)
#   UpdateConversation(archived)   -> Set-ClaudeArchived
#   RUN_STATE_RUNNING              -> host PID alive (+ start time match) OR an interactive claude.exe holding the id
#   brain\<id>\...\transcript.jsonl-> Get-ClaudeTranscriptPath (~\.claude\projects\<encoded-cwd>\<id>.jsonl)
#   (new) Get-ClaudeLastMessage, Stop-ClaudeSession (Rule K: kills only trees this mirror launched)
#
# Registry: <orchestrator dir>\claude-sessions\<uuid>\{session.json, spec.json, prompt.md, result.json,
#           stderr.txt, exit.txt, last-message.md}
# Windows PowerShell 5.1 and pwsh 7 compatible. ASCII only.

$script:ClaudeUtf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:ClaudeTransportDir = $PSScriptRoot

function Get-CtProp($Obj, [string]$Name, $Default = $null) {
    if ($null -eq $Obj) { return $Default }
    if ($Obj -is [System.Collections.IDictionary]) {
        if ($Obj.Contains($Name)) { return $Obj[$Name] }
        return $Default
    }
    $p = $Obj.PSObject.Properties[$Name]
    if ($null -eq $p) { return $Default }
    return $p.Value
}

function Write-CtText([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
    # temp file + atomic swap: a reader sees the old file or the whole new file, never half of it and never
    # "no file" (File.Replace = ReplaceFile on NTFS; the old delete-then-move left a gap a concurrent tick could
    # read as a brand-new empty ledger). Readers open with FileShare.Delete, so the swap never waits on them;
    # a short retry covers other holders (indexer, antivirus).
    $tmp = "$Path.tmp-$PID-" + [guid]::NewGuid().ToString('N').Substring(0, 6)
    [System.IO.File]::WriteAllText($tmp, $Text, $script:ClaudeUtf8NoBom)
    for ($i = 0; ; $i++) {
        try {
            # [NullString]::Value, not $null: PowerShell turns $null into "" for a .NET string parameter, and
            # File.Replace("", ...) throws "The path is not of a legal form" (measured on 5.1).
            if ([System.IO.File]::Exists($Path)) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
            else { [System.IO.File]::Move($tmp, $Path) }
            return
        } catch [System.IO.IOException] {
            if ($i -ge 40) { if ([System.IO.File]::Exists($tmp)) { [System.IO.File]::Delete($tmp) }; throw }
            [System.Threading.Thread]::Sleep(50)
        } catch [System.UnauthorizedAccessException] {
            if ($i -ge 40) { if ([System.IO.File]::Exists($tmp)) { [System.IO.File]::Delete($tmp) }; throw }
            [System.Threading.Thread]::Sleep(50)
        }
    }
}

function Write-CtJson([string]$Path, $Obj) {
    Write-CtText $Path (($Obj | ConvertTo-Json -Depth 10) + "`r`n")
}

function Read-CtText([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    # FileShare.ReadWrite|Delete: never block (or be blocked by) a writer or an atomic replace of the file
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    try {
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)
        try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
    } finally { $fs.Dispose() }
}

function Read-CtJson([string]$Path) {
    $raw = Read-CtText $Path
    if (-not $raw -or -not $raw.Trim()) { return $null }
    return ($raw | ConvertFrom-Json)
}

function ConvertTo-CtArgLine([object[]]$Items) {
    # Windows CommandLineToArgvW quoting: every element reaches the child as exactly one argument.
    $parts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($a in @($Items)) {
        $s = [string]$a
        if ($s.Length -gt 0 -and $s -notmatch '[\s"]') { $parts.Add($s); continue }
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('"')
        $bs = 0
        foreach ($ch in $s.ToCharArray()) {
            if ($ch -eq [char]'\') { $bs++; continue }
            if ($ch -eq [char]'"') {
                [void]$sb.Append(('\' * ($bs * 2 + 1)))
                [void]$sb.Append('"')
                $bs = 0
                continue
            }
            if ($bs -gt 0) { [void]$sb.Append(('\' * $bs)); $bs = 0 }
            [void]$sb.Append($ch)
        }
        if ($bs -gt 0) { [void]$sb.Append(('\' * ($bs * 2))) }
        [void]$sb.Append('"')
        $parts.Add($sb.ToString())
    }
    return ($parts -join ' ')
}

function ConvertFrom-CtArgLine([string]$Line) {
    # The inverse of ConvertTo-CtArgLine: splits a Windows command line the way CommandLineToArgvW does
    # (argv[0] up to the next quote or blank; then 2n backslashes + quote = n backslashes + toggle, 2n+1 = n + a
    # literal quote, "" inside quotes = a literal quote). Used to read a runner's own command line (lane-run binding).
    $out = New-Object 'System.Collections.Generic.List[string]'
    if (-not $Line) { return ,$out.ToArray() }
    $n = $Line.Length
    $i = 0
    if ($Line[0] -eq [char]'"') {
        $j = $Line.IndexOf([char]'"', 1)
        if ($j -lt 0) { $j = $n }
        $out.Add($Line.Substring(1, $j - 1))
        $i = [Math]::Min($j + 1, $n)
    } else {
        while ($i -lt $n -and $Line[$i] -ne [char]' ' -and $Line[$i] -ne [char]"`t") { $i++ }
        $out.Add($Line.Substring(0, $i))
    }
    while ($true) {
        while ($i -lt $n -and ($Line[$i] -eq [char]' ' -or $Line[$i] -eq [char]"`t")) { $i++ }
        if ($i -ge $n) { break }
        $sb = New-Object System.Text.StringBuilder
        $inQ = $false
        while ($i -lt $n) {
            $ch = $Line[$i]
            if (-not $inQ -and ($ch -eq [char]' ' -or $ch -eq [char]"`t")) { break }
            if ($ch -eq [char]'\') {
                $bs = 0
                while ($i -lt $n -and $Line[$i] -eq [char]'\') { $bs++; $i++ }
                if ($i -lt $n -and $Line[$i] -eq [char]'"') {
                    [void]$sb.Append(('\' * [int][Math]::Floor($bs / 2)))
                    if ($bs % 2 -eq 1) { [void]$sb.Append('"'); $i++ }
                } else {
                    [void]$sb.Append(('\' * $bs))
                }
                continue
            }
            if ($ch -eq [char]'"') {
                if ($inQ -and $i + 1 -lt $n -and $Line[$i + 1] -eq [char]'"') { [void]$sb.Append('"'); $i += 2; continue }
                $inQ = -not $inQ
                $i++
                continue
            }
            [void]$sb.Append($ch)
            $i++
        }
        $out.Add($sb.ToString())
    }
    return ,$out.ToArray()
}

function Split-CtLines([string]$Text) {
    if (-not $Text) { return ,@() }
    $l = @($Text -split "`r?`n")
    if ($l.Count -gt 0 -and $l[$l.Count - 1] -eq '') { $l = @($l | Select-Object -First ($l.Count - 1)) }
    return ,$l
}

# Repository-locating variables a git child must never inherit: with them set, `git -C <dir>` would answer for
# another repository or index than the folder named on the command line.
$script:CtGitEnvVars = @('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES',
    'GIT_COMMON_DIR', 'GIT_NAMESPACE', 'GIT_CEILING_DIRECTORIES', 'GIT_DISCOVERY_ACROSS_FILESYSTEM', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT')
$script:CtGitExe = ''

function Get-CtGitExe {
    # git.exe from PATH (never a .cmd/.bat shim, never a git.exe that sits in the current folder)
    if ($script:CtGitExe) { return $script:CtGitExe }
    $here = @()
    foreach ($d in @((Get-Location).ProviderPath, [Environment]::CurrentDirectory)) { if ($d) { $here += (Get-CtNormPath $d) } }
    foreach ($c in @(Get-Command git -CommandType Application -All -ErrorAction SilentlyContinue)) {
        $src = [string]$c.Source
        if (-not $src -or -not [System.IO.Path]::IsPathRooted($src) -or $src -notmatch '(?i)\\git\.exe$') { continue }
        if ($here -contains (Get-CtNormPath (Split-Path -Parent $src))) { continue }
        $script:CtGitExe = $src
        return $src
    }
    throw 'git.exe not found on PATH (a .cmd/.bat shim or a git.exe in the current folder is never used)'
}

function Get-CtNodeExe {
    # node.exe from PATH, by the same rules as git.exe: a rooted .exe, never a .cmd/.bat shim (Invoke-CtNative
    # refuses those), never one that sits in the current folder
    if ($script:CtNodeExe) { return $script:CtNodeExe }
    $here = @()
    foreach ($d in @((Get-Location).ProviderPath, [Environment]::CurrentDirectory)) { if ($d) { $here += (Get-CtNormPath $d) } }
    foreach ($c in @(Get-Command node -CommandType Application -All -ErrorAction SilentlyContinue)) {
        $src = [string]$c.Source
        if (-not $src -or -not [System.IO.Path]::IsPathRooted($src) -or $src -notmatch '(?i)\\node\.exe$') { continue }
        if ($here -contains (Get-CtNormPath (Split-Path -Parent $src))) { continue }
        $script:CtNodeExe = $src
        return $src
    }
    throw 'node.exe not found on PATH (a .cmd/.bat shim or a node.exe in the current folder is never used)'
}

function Invoke-CtNative([string]$Exe, [string[]]$Argv, [string]$Cwd = '') {
    # The ONE way the mirror starts a native program with caller text in its arguments. PowerShell 5.1's '&' does
    # not escape an embedded double quote, so a quote in a worker-written message or reason split it into extra
    # arguments (measured: a commit message added --all; a pause reason became -CloseSession <other id>).
    # Here every element is quoted by CommandLineToArgvW rules (ConvertTo-CtArgLine) and arrives as one argument.
    # Both streams are drained asynchronously (no pipe deadlock past 4 KB) and decoded like '&' decodes them.
    if (-not $Exe -or -not [System.IO.Path]::IsPathRooted($Exe)) { throw "Invoke-CtNative: '$Exe' is not a full path; a PATH or current-folder lookup is never used" }
    if ($Exe -match '(?i)\.(cmd|bat)$') { throw "Invoke-CtNative: '$Exe' is a batch file; cmd.exe re-parses its arguments, so they cannot be passed safely" }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = ConvertTo-CtArgLine @($Argv)
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    # git writes paths and messages as UTF-8 whatever the console code page is (measured: a Cyrillic worktree
    # path read with cp866 came back garbled and was refused); other programs write in the console code page
    $isGit = ([System.IO.Path]::GetFileName($Exe) -ieq 'git.exe')
    $enc = if ($isGit) { New-Object System.Text.UTF8Encoding($false) } else { [Console]::OutputEncoding }
    $psi.StandardOutputEncoding = $enc
    $psi.StandardErrorEncoding = $enc
    if ($Cwd) { $psi.WorkingDirectory = $Cwd }
    if ($isGit) {
        foreach ($v in $script:CtGitEnvVars) { if ($psi.EnvironmentVariables.ContainsKey($v)) { $psi.EnvironmentVariables.Remove($v) } }
        $psi.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'   # status never takes an opportunistic index lock
    }
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    try {
        try { $p.StandardInput.Close() } catch {}
        $oT = $p.StandardOutput.ReadToEndAsync()
        $eT = $p.StandardError.ReadToEndAsync()
        $p.WaitForExit()
        $res = [pscustomobject]@{ Exit = $p.ExitCode; Out = (Split-CtLines $oT.Result); Err = (Split-CtLines $eT.Result) }
    } finally { $p.Dispose() }
    return $res
}

function Assert-CtSessionId([string]$Id) {
    # ids reach us from evaluator command lines; refuse anything that is not a bare UUID (no path tricks)
    # \z, never $: in .NET '$' also matches before a final line feed ('<uuid>\n' passed)
    if ($Id -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\z') {
        throw "Not a Claude session id (UUID expected): '$Id'"
    }
}

function New-ClaudeCtx {
    param([string]$ConfigPath, [string]$StatePath, [string]$Ops)
    $cfg = Read-CtJson $ConfigPath
    if ($null -eq $cfg) { throw "Claude mirror config not found or empty: $ConfigPath" }
    $orchDir = Split-Path -Parent $StatePath
    $proj = [string](Get-CtProp $cfg 'projects_dir' '')
    if (-not $proj) { $proj = Join-Path $env:USERPROFILE '.claude\projects' }
    return [pscustomobject]@{
        Config      = $cfg
        ConfigPath  = $ConfigPath
        Ops         = $Ops
        OrchDir     = $orchDir
        RegistryDir = (Join-Path $orchDir 'claude-sessions')
        ProjectsDir = $proj
        ProcCache   = $null
    }
}

function Test-ClaudeTransport($Ctx) {
    $exe = [string](Get-CtProp $Ctx.Config 'claude_exe' '')
    if (-not $exe -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) {
        throw "Claude transport unavailable: claude_exe not found ('$exe') in $($Ctx.ConfigPath)"
    }
    if (-not (Test-Path -LiteralPath $Ctx.RegistryDir)) { [void](New-Item -ItemType Directory -Force -Path $Ctx.RegistryDir) }
}

function Get-ClaudeSelfSessionId {
    # claude-orch-run.ps1 sets this for the evaluator it launches, so the tick never tracks its own evaluator
    return [string]$env:AGENTOPS_ORCH_SELF_ID
}

function Resolve-ClaudeModel($Ctx, [string]$Model) {
    $aliases = Get-CtProp $Ctx.Config 'model_aliases' $null
    $hit = [string](Get-CtProp $aliases $Model '')
    if ($hit) { return $hit }
    if ($Model) { return $Model }
    return [string](Get-CtProp (Get-CtProp $Ctx.Config 'worker') 'model' 'claude-opus-5-5')
}

function Get-CtStartTicks([int]$ProcessId) {
    if ($ProcessId -le 0) { return [long]0 }
    try { return [long](Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().Ticks } catch { return [long]0 }
}

function Test-CtPidIdentity([int]$ProcessId, [long]$Ticks) {
    # PID + start time: a PID that Windows reused for another program never counts as ours
    if ($ProcessId -le 0 -or $Ticks -le 0) { return $false }
    return ((Get-CtStartTicks $ProcessId) -eq $Ticks)
}

function Get-CtHostIdentity($Rec) {
    # The host's identity comes from session.json (written by the launcher) or, if the launcher died between
    # Win32_Process.Create and its own record update, from host.json (written by the host itself, first thing).
    $hostPid = [int](Get-CtProp $Rec 'host_pid' 0)
    $ticks = [long](Get-CtProp $Rec 'host_start_ticks' 0)
    if ($hostPid -le 0 -or $ticks -le 0) {
        $hj = $null
        try { $hj = Read-CtJson (Join-Path (Split-Path -Parent ([string](Get-CtProp $Rec 'exit_file' ''))) 'host.json') } catch { $hj = $null }
        if ($hj) { $hostPid = [int](Get-CtProp $hj 'pid' 0); $ticks = [long](Get-CtProp $hj 'start_ticks' 0) }
    }
    return [pscustomobject]@{ Pid = $hostPid; Ticks = $ticks }
}

function Get-CtWorkerIdentity($Rec) {
    # claude.exe (or the configured exe) started by the host; recorded by the host right after Start-Process
    $wj = $null
    try { $wj = Read-CtJson (Join-Path (Split-Path -Parent ([string](Get-CtProp $Rec 'exit_file' ''))) 'worker.json') } catch { $wj = $null }
    return [pscustomobject]@{ Pid = [int](Get-CtProp $wj 'pid' 0); Ticks = [long](Get-CtProp $wj 'start_ticks' 0) }
}

function Test-CtHostAlive($Rec) {
    $h = Get-CtHostIdentity $Rec
    return (Test-CtPidIdentity $h.Pid $h.Ticks)
}

function Test-CtWorkerAlive($Rec) {
    $w = Get-CtWorkerIdentity $Rec
    return (Test-CtPidIdentity $w.Pid $w.Ticks)
}

function Test-CtLaunchPending($Rec) {
    # Registered, Win32_Process.Create not yet confirmed (no host identity anywhere, no exit.txt) and launched
    # under 60 s ago: still starting, never "idle" (a concurrent tick must not evaluate it).
    $h = Get-CtHostIdentity $Rec
    if ($h.Pid -gt 0) { return $false }
    if (Test-Path -LiteralPath ([string](Get-CtProp $Rec 'exit_file' '')) -PathType Leaf) { return $false }
    $lt = [long](Get-CtProp $Rec 'launched_ticks' 0)
    if ($lt -le 0) { return $false }
    return (([DateTime]::UtcNow.Ticks - $lt) -lt [TimeSpan]::FromSeconds(60).Ticks)
}

function Initialize-CtJobType {
    if ('AgentOpsCtJob' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class AgentOpsCtJob {
    [StructLayout(LayoutKind.Sequential)] struct BASIC { public long PerProcessUserTimeLimit; public long PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize; public UIntPtr MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass; public uint SchedulingClass; }
    [StructLayout(LayoutKind.Sequential)] struct IOC { public ulong R1; public ulong R2; public ulong R3; public ulong R4; public ulong R5; public ulong R6; }
    [StructLayout(LayoutKind.Sequential)] struct EXT { public BASIC Basic; public IOC Io; public UIntPtr ProcessMemoryLimit; public UIntPtr JobMemoryLimit; public UIntPtr PeakProcessMemoryUsed; public UIntPtr PeakJobMemoryUsed; }
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr attrs, string name);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int cls, ref EXT info, uint len);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr proc);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateJobObject(IntPtr job, uint code);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
    public static IntPtr NewKillOnClose() {
        IntPtr j = CreateJobObject(IntPtr.Zero, null);
        if (j == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        EXT e = new EXT();
        e.Basic.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if (!SetInformationJobObject(j, 9, ref e, (uint)Marshal.SizeOf(typeof(EXT)))) {
            int err = Marshal.GetLastWin32Error();
            CloseHandle(j);
            throw new System.ComponentModel.Win32Exception(err);
        }
        return j;
    }
    public static void Assign(IntPtr job, IntPtr proc) { if (!AssignProcessToJobObject(job, proc)) throw new System.ComponentModel.Win32Exception(); }
    public static void Terminate(IntPtr job) { TerminateJobObject(job, 1); }
}
'@
}

function New-CtKillOnCloseJob([System.Diagnostics.Process]$Proc) {
    # Puts $Proc (and every child it starts from now on) in a job that the OS kills as soon as the last handle
    # closes, i.e. when the calling PowerShell process ends for ANY reason (crash, taskkill, window closed,
    # Task Scheduler stop). The handle is never closed explicitly; process exit closes it.
    # Fail-closed contract: callers MUST terminate $Proc and abort launch if this throws.
    if ($env:AGENTOPS_FAULT_JOB_FAIL -eq '1') {
        throw [System.InvalidOperationException]::new('fault-injected: kill-on-close job creation refused')
    }
    Initialize-CtJobType
    $job = [AgentOpsCtJob]::NewKillOnClose()
    [AgentOpsCtJob]::Assign($job, $Proc.Handle)
    return $job
}

function ConvertTo-CtFullPath([string]$P) {
    if (-not $P) { return '' }
    return ([System.IO.Path]::GetFullPath($P)).TrimEnd('\')
}

function Get-CtNormPath([string]$P) {
    # Comparison key for a path: full path, no trailing '\', lowercase (shared by the tick and the wrapper)
    if (-not $P) { return '' }
    try { $P = [System.IO.Path]::GetFullPath($P) } catch {}
    return $P.TrimEnd('\').ToLowerInvariant()
}

function Test-CtFeatureWorktree([string]$Work, [string]$Ops) {
    # Normalized structural check (the raw-string regex let 'x-wt\..\live' through and refused 'C:/..-wt/..'):
    # no '..' segment, a plain drive path, an existing folder, a feature-worktree name (*-wt\* or \wt-*), and
    # never inside $Ops. Which repository the folder really is comes from git: Resolve-CtWorkIdentity.
    if (-not $Work) { return 'work dir is empty' }
    if ($Work -match '(^|[\\/])\.\.([\\/]|$)') { return "work '$Work' contains a '..' segment" }
    $full = ''
    try { $full = ConvertTo-CtFullPath $Work } catch { return "work '$Work' is not a valid path" }
    # \\?\ and \\.\ prefixes and UNC paths name the same folder under another spelling: refused, never compared
    if ($full -notmatch '^[A-Za-z]:\\') { return "work '$Work' must be a plain drive path (X:\...), not a \\?\, \\.\ or UNC path" }
    if (-not (Test-Path -LiteralPath $full -PathType Container)) { return "work dir missing or not a folder: '$full'" }
    if ($full -notmatch '(?i)(-wt\\|\\wt-[^\\]+)') { return "work '$full' is not a feature worktree (*-wt\* or wt-*); never a live checkout" }
    if ($Ops) {
        $o = (ConvertTo-CtFullPath $Ops).ToLowerInvariant()
        $f = $full.ToLowerInvariant()
        if ($f -eq $o -or $f.StartsWith($o + '\')) { return "work '$full' is inside the ops folder" }
    }
    return ''
}

function Resolve-CtWorkIdentity([string]$Work) {
    # git's own identity of a worktree folder: top folder, git dir, common dir (git rev-parse, absolute paths).
    # A string compare of STAGE.json paths cannot see that a subfolder, a junction or a \\?\ spelling is the same
    # repository; git can (measured: a junction and a subfolder both report the real top folder).
    # Why = '' when $Work is the top of a LINKED worktree. Toplevel/GitDir/CommonDir are filled whenever git
    # answered, even with a Why (Antigravity claims use them to cover a whole worktree from any folder in it).
    $res = [pscustomobject]@{ Why = ''; Toplevel = ''; GitDir = ''; CommonDir = '' }
    $full = ''
    try { $full = ConvertTo-CtFullPath $Work } catch { $res.Why = "work '$Work' is not a valid path"; return $res }
    if ($full -notmatch '^[A-Za-z]:\\') { $res.Why = "work '$Work' must be a plain drive path (X:\...), not a \\?\, \\.\ or UNC path"; return $res }
    $r = Invoke-CtNative (Get-CtGitExe) @('-C', $full, 'rev-parse', '--path-format=absolute', '--show-toplevel', '--git-dir', '--git-common-dir')
    $lines = @($r.Out | Where-Object { $_ -and $_.Trim() })
    if ($r.Exit -ne 0 -or $lines.Count -ne 3) {
        $res.Why = "work '$full' is not a git worktree (git rev-parse exit $($r.Exit): $((@($r.Err) + @($r.Out)) -join ' '))"
        return $res
    }
    $res.Toplevel = ConvertTo-CtFullPath $lines[0]
    $res.GitDir = ConvertTo-CtFullPath $lines[1]
    $res.CommonDir = ConvertTo-CtFullPath $lines[2]
    if ((Get-CtNormPath $res.Toplevel) -ne (Get-CtNormPath $full)) {
        $res.Why = "work '$full' is not the top of its git worktree (git: '$($res.Toplevel)'; a subfolder, junction or short-name spelling is never accepted)"
    } elseif ((Get-CtNormPath $res.GitDir) -eq (Get-CtNormPath $res.CommonDir)) {
        $res.Why = "work '$full' is the main checkout of its repository (git dir = common dir), not a linked feature worktree"
    }
    return $res
}

function Test-CtSameWorktree($A, $B) {
    # One worktree however it is spelled: same git dir or same top folder (both from git, normalized)
    if ($null -eq $A -or $null -eq $B) { return $false }
    $ga = Get-CtNormPath ([string](Get-CtProp $A 'GitDir' '')); $gb = Get-CtNormPath ([string](Get-CtProp $B 'GitDir' ''))
    if ($ga -and $ga -eq $gb) { return $true }
    $ta = Get-CtNormPath ([string](Get-CtProp $A 'Toplevel' '')); $tb = Get-CtNormPath ([string](Get-CtProp $B 'Toplevel' ''))
    return [bool]($ta -and $ta -eq $tb)
}

function Get-CtRecIdentity($Rec) {
    # The git identity a session recorded at launch ($null for a record written before 2026-12-13)
    $gd = [string](Get-CtProp $Rec 'git_dir' '')
    if (-not $gd) { return $null }
    return [pscustomobject]@{ Toplevel = [string](Get-CtProp $Rec 'toplevel' ''); GitDir = $gd; CommonDir = [string](Get-CtProp $Rec 'common_dir' '') }
}

function Get-CtGitBaseArgs($Ident) {
    # git bound to one recorded worktree: explicit git dir + work tree (no discovery from a folder, no .git file
    # read), and no repository-configured fsmonitor command
    return @("--git-dir=$($Ident.GitDir)", "--work-tree=$($Ident.Toplevel)", '-c', 'core.fsmonitor=false')
}

function Get-CtStagedFiles($Ident) {
    $r = Invoke-CtNative (Get-CtGitExe) (@(Get-CtGitBaseArgs $Ident) + @('diff', '--cached', '--name-only')) $Ident.Toplevel
    if ($r.Exit -ne 0) { throw "git diff --cached failed in $($Ident.Toplevel) (exit $($r.Exit)): $((@($r.Err) + @($r.Out)) -join ' ')" }
    return @($r.Out | Where-Object { $_ -and $_.Trim() })   # unrolled: callers collect with @(...)
}

function Get-CtAntigravityClaims($Ctx, [string]$Ops) {
    # Read-only. Lanes (and their STAGE.json work dirs, resolved by git where possible) that the Antigravity ledger
    # holds as RUNNING / PAUSED_HUMAN. Shared by the tick (launch) and the wrapper (git time).
    $claims = New-Object 'System.Collections.Generic.List[object]'
    $agPath = [string](Get-CtProp $Ctx.Config 'antigravity_state' '')
    if (-not $agPath -or -not (Test-Path -LiteralPath $agPath -PathType Leaf)) { return $claims }
    # An existing ledger that reads empty/half-written (Antigravity mid-rewrite) is retried, then refuses:
    # an unreadable ledger never counts as "no claims" (fail closed).
    $ag = $null
    for ($i = 0; $i -lt 20; $i++) {
        try { $ag = Read-CtJson $agPath } catch { $ag = $null }
        if ($null -ne $ag) { break }
        [System.Threading.Thread]::Sleep(50)
    }
    if ($null -eq $ag) { throw "Antigravity ledger $agPath exists but is unreadable (retried 1 s); not treating it as 'no claims'" }
    $sess = Get-CtProp $ag 'sessions' $null
    if ($null -eq $sess) { return $claims }
    foreach ($p in $sess.PSObject.Properties) {
        $st = [string](Get-CtProp $p.Value 'status' '')
        if ($st -ne 'RUNNING' -and $st -ne 'PAUSED_HUMAN') { continue }
        $lane = [string](Get-CtProp $p.Value 'lane' '')
        $work = ''
        if ($lane) {
            $sj = Join-Path $Ops "lanes\$lane\STAGE.json"
            try { $work = [string](Get-CtProp (Read-CtJson $sj) 'work' '') } catch { $work = '' }
        }
        $ident = $null
        if ($work) {
            try { $wi = Resolve-CtWorkIdentity $work; if ($wi.GitDir) { $ident = $wi } } catch { $ident = $null }
        }
        $claims.Add([pscustomobject]@{ Id = $p.Name; Lane = $lane; Work = $work; Status = $st; Ident = $ident })
    }
    return $claims
}

function Test-CtClaimHit($Claim, [string]$Lane, $Ident) {
    # A claim covers its lane id and its whole worktree (by git identity), or - when git cannot resolve the claimed
    # folder - that folder, anything inside it and anything containing it (lexical fallback)
    if ($Claim.Lane -and $Lane -and $Claim.Lane -eq $Lane) { return $true }
    if ($null -ne $Claim.Ident -and (Test-CtSameWorktree $Claim.Ident $Ident)) { return $true }
    if ($Claim.Work) {
        $c = Get-CtNormPath $Claim.Work
        foreach ($t in @((Get-CtNormPath ([string](Get-CtProp $Ident 'Toplevel' ''))))) {
            if ($c -and $t -and ($c -eq $t -or $t.StartsWith($c + '\') -or $c.StartsWith($t + '\'))) { return $true }
        }
    }
    return $false
}

function Get-CtBriefHeader([string]$Text) {
    # The ONE reader of a worker brief's header, for the tick and the wrapper alike (each used its own regex, and
    # a second header line or text hidden in a comment slipped between them). Why = '' when the brief has exactly
    # one header-like line and it is the strict v5 form.
    # Brief v5.1: CANON prepends the static warm prefix (briefs\WORKER-PREFIX-v5.md) at byte 0 of every emitted
    # .worker.md, so the header is found multiline ((?m)), never at byte 0. The prefix header may appear once and
    # only as the very first line (Prefix = 'v5.1'); anywhere else, or twice, it is a re-gated worker or planted
    # text before the header. Header lines stay strict v5: CANON v5 refuses a v4 brief anyway.
    $r = [pscustomobject]@{ Why = ''; Lane = ''; Turn = 0; Kind = ''; Line = ''; Prefix = '' }
    if ($Text.Contains('<!--') -or $Text.Contains('-->')) {
        $r.Why = "brief contains an HTML comment ('<!--' or '-->'); a worker brief carries no hidden text (CANON strips comments, so one left here was nested or planted)"
        return $r
    }
    if ($Text -match '\r(?!\n)') { $r.Why = 'brief contains a lone CR (carriage return without a line feed); it hides line starts from line-based checks'; return $r }
    if ($Text -match '[\u00A0\u200B-\u200D\uFEFF\uFF03]') { $r.Why = "brief contains a no-break space, zero-width character, BOM or fullwidth '#' (look-alike header text)"; return $r }
    if ($Text -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0085\u2028\u2029]') { $r.Why = 'brief contains a control character or a Unicode line separator (only TAB and CRLF/LF are allowed); it hides line starts from line-based checks'; return $r }
    $pf = [regex]::Matches($Text, '(?im)^[ \t>]*#+[ \t]*AGENTOPS[ \t]+WORKER\b')
    if ($pf.Count -gt 1) { $r.Why = "brief has $($pf.Count) '# AGENTOPS WORKER' prefix headers; a v5.1 worker brief carries exactly one, as its first line (a worker of a worker)"; return $r }
    if ($pf.Count -eq 1) {
        if ($pf[0].Index -ne 0 -or $Text -notmatch '\A# AGENTOPS WORKER v5\.1 -- STATIC WARM PREFIX[ \t]*\r?\n') {
            $r.Why = "a '# AGENTOPS WORKER' prefix header is allowed only as the first line, exactly '# AGENTOPS WORKER v5.1 -- STATIC WARM PREFIX' (CANON writes it at byte 0)"
            return $r
        }
        $r.Prefix = 'v5.1'
    }
    $n = ([regex]::Matches($Text, '(?im)^[ \t>]*#+[ \t]*BRIEF\b')).Count
    if ($n -ne 1) { $r.Why = "brief has $n header-like '# BRIEF' lines; exactly one is allowed"; return $r }
    $m = [regex]::Match($Text, '(?m)^# BRIEF v5 \| ([A-Za-z0-9][A-Za-z0-9._-]*) \| turn (\d+) \| (FIX|REVIEW|DESIGN|RESEARCH|DEPLOY)[ \t]*\r?$')
    if (-not $m.Success) { $r.Why = "brief header must be exactly '# BRIEF v5 | <lane> | turn <N> | FIX|REVIEW|DESIGN|RESEARCH|DEPLOY'"; return $r }
    $r.Lane = $m.Groups[1].Value
    $r.Turn = [int]$m.Groups[2].Value
    $r.Kind = $m.Groups[3].Value
    $r.Line = $m.Value.TrimEnd()
    return $r
}

function Test-CtBriefDeploy([string]$Text, [string]$Kind) {
    # DEPLOY in any spelling the reviews found: the header kind, a line that starts with 'deploy' as a label or
    # heading (bullets, numbers, '#', '>', table pipes, bold/italic marks), or 'deploy ... allowed ... yes'.
    # Not caught (Known limits): deploy steps written as plain prose inside a FIX block.
    if ($Kind -eq 'DEPLOY') { return $true }
    # also with a task checkbox ('- [ ] **DEPLOY:**') and code / bracket marks ('- `DEPLOY:`', '- [DEPLOY]')
    if ($Text -match '(?im)^[ \t>|]*(?:[-*+][ \t]+|\d+[.)][ \t]+)?(?:\[[ xX]?\][ \t]*)?(?:#{1,6}[ \t]*)?[*_`\[]{0,4}[ \t]*deploy\b') { return $true }
    if ($Text -match '(?i)\bdeploy\W{0,10}allowed\W{0,12}yes\b') { return $true }
    return $false
}

function Get-CtProcSnapshot($Ctx) {
    if ($null -eq $Ctx.ProcCache) {
        $Ctx.ProcCache = @(Get-CimInstance -ClassName Win32_Process -ErrorAction SilentlyContinue |
            Select-Object ProcessId, ParentProcessId, Name, CommandLine)
    }
    return $Ctx.ProcCache
}

function Test-CtInteractive($Ctx, [string]$Id) {
    # Xel answers a paused lane with `claude -r <id>` (documented in CLAUDE-MIRROR.md): that live process holds the
    # session, so it counts as RUNNING. The mirror's own headless worker (`-p --session-id <id>`) is NOT interactive:
    # it is tracked by its recorded identity (worker.json), so it is excluded here.
    $rx = '(?i)(^|\s)(-r|--resume)(\s+|=)"?' + [regex]::Escape($Id)
    foreach ($p in (Get-CtProcSnapshot $Ctx)) {
        if ($p.Name -ne 'claude.exe') { continue }
        $cl = [string]$p.CommandLine
        if (-not $cl) { continue }
        if ($cl -match '(?i)--session-id') { continue }
        if ($cl -match $rx) { return $true }
    }
    return $false
}

function Test-CtResumedRecently($Ctx, $Rec, [string]$Transcript) {
    # A resume that does not show the id on the command line (`claude -c`, the -r picker) is still visible in the
    # transcript: written AFTER the headless turn ended (exit.txt) and within interactive_quiet_minutes.
    $q = [double](Get-CtProp $Ctx.Config 'interactive_quiet_minutes' 10)
    if ($q -le 0 -or -not $Transcript -or -not (Test-Path -LiteralPath $Transcript -PathType Leaf)) { return $false }
    $ex = [string](Get-CtProp $Rec 'exit_file' '')
    if (-not $ex -or -not (Test-Path -LiteralPath $ex -PathType Leaf)) { return $false }
    $tt = (Get-Item -LiteralPath $Transcript).LastWriteTimeUtc
    if ($tt -le (Get-Item -LiteralPath $ex).LastWriteTimeUtc) { return $false }
    return ((([DateTime]::UtcNow) - $tt).TotalMinutes -lt $q)
}

function ConvertTo-CtProjectFolder([string]$Path) {
    # measured on claude 2.1.337: every ':' '\' '/' '.' '_' of the cwd becomes '-' (case kept)
    return ($Path.TrimEnd('\') -replace '[:\\/._]', '-')
}

function Format-CtStamp([datetime]$Utc) {
    # Ledger comparison token (PAUSED/CLOSED "same updateTime" check). The 'utc:' prefix keeps it a plain string
    # through ConvertFrom-Json on pwsh 7, which silently turns ISO-8601-looking strings into culture-formatted
    # DateTime values (measured: a pause written by one tick never matched the next tick under pwsh).
    return ('utc:' + $Utc.ToUniversalTime().ToString('yyyy-MM-dd HH:mm:ss.fffffff', [System.Globalization.CultureInfo]::InvariantCulture))
}

function Get-CtSessionDir($Ctx, [string]$Id) { return (Join-Path $Ctx.RegistryDir $Id) }

function Read-ClaudeSessionRec($Ctx, [string]$Id) {
    Assert-CtSessionId $Id
    return (Read-CtJson (Join-Path (Get-CtSessionDir $Ctx $Id) 'session.json'))
}

function Get-ClaudeTranscriptPath($Ctx, [string]$Id, [string]$Work = '') {
    if ($Work) {
        $p = Join-Path (Join-Path $Ctx.ProjectsDir (ConvertTo-CtProjectFolder $Work)) "$Id.jsonl"
        if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
    }
    if (Test-Path -LiteralPath $Ctx.ProjectsDir) {
        foreach ($d in (Get-ChildItem -LiteralPath $Ctx.ProjectsDir -Directory -ErrorAction SilentlyContinue)) {
            $p = Join-Path $d.FullName "$Id.jsonl"
            if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
        }
    }
    return ''
}

function ConvertTo-ClaudeConversation($Ctx, $Rec) {
    $id = [string]$Rec.id
    $work = [string](Get-CtProp $Rec 'work' '')
    $tr = Get-ClaudeTranscriptPath $Ctx $id $work
    $hostAlive = Test-CtHostAlive $Rec
    $workerAlive = Test-CtWorkerAlive $Rec            # host gone but its worker still alive = orphaned, still ours
    $pending = (-not $hostAlive) -and (Test-CtLaunchPending $Rec)
    $alive = $hostAlive -or $workerAlive -or $pending
    $interactive = $false
    $how = ''
    if ($hostAlive) { $how = 'host' } elseif ($workerAlive) { $how = 'orphaned-worker' } elseif ($pending) { $how = 'launch-pending' }
    if (-not $alive) {
        if (Test-CtInteractive $Ctx $id) { $interactive = $true; $how = 'interactive' }
        elseif (Test-CtResumedRecently $Ctx $Rec $tr) { $interactive = $true; $how = 'resumed' }
    }
    $newest = $null
    foreach ($f in @($tr, [string](Get-CtProp $Rec 'stdout' ''), [string](Get-CtProp $Rec 'stderr' ''), [string](Get-CtProp $Rec 'exit_file' ''))) {
        if ($f -and (Test-Path -LiteralPath $f -PathType Leaf)) {
            $t = (Get-Item -LiteralPath $f).LastWriteTimeUtc
            if ($null -eq $newest -or $t -gt $newest) { $newest = $t }
        }
    }
    # updateTime changes on any worker activity and stays put while the session is idle (PAUSED stays PAUSED)
    $upd = if ($null -ne $newest) { Format-CtStamp $newest } else { [string](Get-CtProp $Rec 'launched_at_utc' '') }
    return [pscustomobject]@{
        id          = $id
        state       = [pscustomobject]@{
            summary    = [string](Get-CtProp $Rec 'summary' '')
            runState   = if ($alive -or $interactive) { 'RUN_STATE_RUNNING' } else { 'RUN_STATE_IDLE' }
            updateTime = $upd
        }
        metadata    = [pscustomobject]@{ projectId = [string](Get-CtProp $Rec 'project_id' '') }
        annotations = [pscustomobject]@{ title = [string](Get-CtProp $Rec 'title' '') }
        lane        = [string](Get-CtProp $Rec 'lane' '')
        work        = $work
        transcript  = $tr
        interactive = $interactive
        how         = $how
        hostAlive   = $hostAlive
        hostPid     = (Get-CtHostIdentity $Rec).Pid
        workerPid   = (Get-CtWorkerIdentity $Rec).Pid
        record      = $Rec
    }
}

function Get-ClaudeSessions($Ctx, [switch]$IncludeArchived) {
    $out = New-Object 'System.Collections.Generic.List[object]'
    if (-not (Test-Path -LiteralPath $Ctx.RegistryDir)) { return $out }
    foreach ($d in (Get-ChildItem -LiteralPath $Ctx.RegistryDir -Directory -ErrorAction SilentlyContinue)) {
        $rec = $null
        try { $rec = Read-CtJson (Join-Path $d.FullName 'session.json') } catch { $rec = $null }
        if ($null -eq $rec) { continue }
        if (-not $IncludeArchived -and [bool](Get-CtProp $rec 'archived' $false)) { continue }   # = ListConversations includeArchived=false
        $out.Add((ConvertTo-ClaudeConversation $Ctx $rec))
    }
    return $out
}

function Get-ClaudeSession($Ctx, [string]$Id) {
    $rec = Read-ClaudeSessionRec $Ctx $Id
    if ($null -eq $rec) { throw "Unknown Claude mirror session: $Id (no $((Get-CtSessionDir $Ctx $Id))\session.json)" }
    return (ConvertTo-ClaudeConversation $Ctx $rec)
}

function Get-ClaudeSummaryLine([string]$Text) {
    foreach ($l in ($Text -split "`r?`n")) {
        if ($l -match '^# BRIEF v[45] \|') { return $l.Trim() }
    }
    foreach ($l in ($Text -split "`r?`n")) {
        $t = $l.Trim()
        if ($t -and -not $t.StartsWith('<!--')) { return $t }
    }
    return ''
}

function New-ClaudeSession {
    param($Ctx, [string]$Title, [string]$Model, [string[]]$Tags, [string]$PromptFile,
          [string]$ProjectId, [string]$Lane, [string]$Work, $Identity = $null, [string[]]$StagedAtLaunch = @())
    Test-ClaudeTransport $Ctx
    $cfg = $Ctx.Config
    $w = Get-CtProp $cfg 'worker' $null
    $id = [guid]::NewGuid().ToString()
    $dir = Get-CtSessionDir $Ctx $id
    [void](New-Item -ItemType Directory -Force -Path $dir)

    $promptCopy = Join-Path $dir 'prompt.md'
    Copy-Item -LiteralPath $PromptFile -Destination $promptCopy   # later edits to the brief never change what was sent
    $promptText = Read-CtText $promptCopy
    $stdout   = Join-Path $dir 'result.json'
    $stderr   = Join-Path $dir 'stderr.txt'
    $exitFile = Join-Path $dir 'exit.txt'

    $argv = New-Object 'System.Collections.Generic.List[string]'
    foreach ($a in @(Get-CtProp $cfg 'claude_prefix_args' @())) { if ($null -ne $a) { $argv.Add([string]$a) } }
    foreach ($a in @('-p', '--session-id', $id, '--output-format', 'json', '--model', $Model)) { $argv.Add($a) }
    foreach ($a in @(Get-CtProp $w 'permission_args' @())) { if ($null -ne $a) { $argv.Add([string]$a) } }
    $nm = if ($Lane) { $Lane } else { $Title }
    $nm = ($nm -replace '[^A-Za-z0-9._-]', '-')
    if ($nm.Length -gt 60) { $nm = $nm.Substring(0, 60) }
    $argv.Add('--name'); $argv.Add("agentops-$nm")
    $budget = [double](Get-CtProp $w 'max_budget_usd' 0)
    if ($budget -gt 0) { $argv.Add('--max-budget-usd'); $argv.Add($budget.ToString([System.Globalization.CultureInfo]::InvariantCulture)) }
    foreach ($a in @(Get-CtProp $w 'extra_args' @())) { if ($null -ne $a) { $argv.Add([string]$a) } }

    $spec = [ordered]@{
        schema     = 'agentops-claude-host/1'
        session_id = $id
        exe        = [string](Get-CtProp $cfg 'claude_exe' '')
        args       = @($argv)
        cwd        = $Work
        stdin      = $promptCopy
        stdout     = $stdout
        stderr     = $stderr
        exit_file  = $exitFile
        env        = (Get-CtProp $w 'env' $null)
    }
    $specPath = Join-Path $dir 'spec.json'
    Write-CtJson $specPath $spec

    $rec = [ordered]@{
        schema           = 'agentops-claude-session/1'
        id               = $id
        lane             = $Lane
        project_id       = $ProjectId
        work             = $Work
        toplevel         = [string](Get-CtProp $Identity 'Toplevel' '')    # git identity at launch: the wrapper
        git_dir          = [string](Get-CtProp $Identity 'GitDir' '')      # runs git only in THIS worktree
        common_dir       = [string](Get-CtProp $Identity 'CommonDir' '')
        staged_at_launch = @($StagedAtLaunch)
        title            = $Title
        model            = $Model
        tags             = @($Tags)
        summary          = (Get-ClaudeSummaryLine $promptText)
        launched_at      = (Get-Date -Format 'yyyy-MM-dd HH:mm')
        launched_at_utc  = (Format-CtStamp (Get-Date))
        launched_ticks   = [DateTime]::UtcNow.Ticks
        host_pid         = 0
        host_start_ticks = 0
        prompt           = $promptCopy
        stdout           = $stdout
        stderr           = $stderr
        exit_file        = $exitFile
        archived         = $false
        archived_tags    = @()
        archived_at      = ''
    }
    $recPath = Join-Path $dir 'session.json'
    Write-CtJson $recPath $rec   # registered BEFORE the launch: a started worker is never untracked

    # Same launch path as lane-run.ps1: Win32_Process.Create puts the host outside the caller's process tree,
    # so the worker survives the tick / evaluator that launched it (Rule K standing exception, see CLAUDE-MIRROR.md).
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $hostScript = Join-Path $script:ClaudeTransportDir 'claude-worker-host.ps1'
    $cmdLine = ConvertTo-CtArgLine @($ps51, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $hostScript, '-Spec', $specPath)
    $rv = -1
    try {
        $startupClass = Get-CimClass -ClassName Win32_ProcessStartup
        $startup = New-CimInstance -CimClass $startupClass -Property @{ ShowWindow = [uint16]0 } -ClientOnly
        $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
            CommandLine               = $cmdLine
            CurrentDirectory          = $Work
            ProcessStartupInformation = $startup
        }
        $rv = [int]$r.ReturnValue
        if ($rv -ne 0) { throw "Win32_Process.Create failed for Claude worker host (ReturnValue=$rv)" }
    } catch {
        # Never leave a registered-but-never-started session behind (it would surface as NEW_IDLE forever)
        $rec.archived = $true
        $rec.archived_tags = @('launch-failed')
        $rec.archived_at = (Get-Date -Format 'yyyy-MM-dd HH:mm')
        Write-CtJson $recPath $rec
        throw
    }
    $rec.host_pid = [int]$r.ProcessId
    $rec.host_start_ticks = Get-CtStartTicks $rec.host_pid
    Write-CtJson $recPath $rec
    return $id
}

function Set-ClaudeArchived($Ctx, [string]$Id, [string[]]$Tags) {
    $rec = Read-ClaudeSessionRec $Ctx $Id
    if ($null -eq $rec) { throw "Unknown Claude mirror session: $Id" }
    # Rule K, enforced where archiving happens (not in one caller): an archived session drops out of every list,
    # so archiving a live one would orphan it from max_concurrent, lane guards, RUNNING tracking and PROCESSES.
    if ((Test-CtHostAlive $rec) -or (Test-CtWorkerAlive $rec) -or (Test-CtLaunchPending $rec)) {
        throw "Session $Id is still running; archiving it would orphan a live worker (Rule K). Stop it first: claude-orch-tick.ps1 -StopSession $Id"
    }
    $rec.archived = $true
    $rec.archived_tags = @($Tags)
    $rec.archived_at = (Get-Date -Format 'yyyy-MM-dd HH:mm')
    Write-CtJson (Join-Path (Get-CtSessionDir $Ctx $Id) 'session.json') $rec
}

function Get-CtTranscriptLastText([string]$Path) {
    if (-not $Path) { return '' }
    $lines = (Read-CtText $Path) -split "`r?`n"
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
        $l = $lines[$i]
        if ($l -notmatch '"type"\s*:\s*"assistant"') { continue }
        $o = $null
        try { $o = $l | ConvertFrom-Json } catch { continue }
        if ([string](Get-CtProp $o 'type' '') -ne 'assistant') { continue }
        $msg = Get-CtProp $o 'message' $null
        $c = Get-CtProp $msg 'content' $null
        if ($c -is [string]) { if ($c.Trim()) { return $c } ; continue }
        $texts = @()
        foreach ($part in @($c)) {
            if ([string](Get-CtProp $part 'type' '') -eq 'text') { $texts += [string](Get-CtProp $part 'text' '') }
        }
        $joined = ($texts -join "`n").Trim()
        if ($joined) { return $joined }
    }
    return ''
}

function Get-CtTranscriptContext([string]$Path) {
    # Context size of a session's LAST model call = input + cache-write + cache-read tokens of the last assistant
    # line that carries usage (the snowball the -ReuseEvaluator rotation caps). Cache-read alone reads ~0 after the
    # 5-minute cache TTL lapses, so the sum is used. 0 = unknown (no transcript / no usage).
    if (-not $Path) { return [long]0 }
    $lines = (Read-CtText $Path) -split "`r?`n"
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
        $l = $lines[$i]
        if ($l -notmatch '"type"\s*:\s*"assistant"' -or $l -notmatch '"usage"') { continue }
        $o = $null
        try { $o = $l | ConvertFrom-Json } catch { continue }
        $u = Get-CtProp (Get-CtProp $o 'message' $null) 'usage' $null
        if ($null -eq $u) { continue }
        $sum = [long]0
        foreach ($k in @('input_tokens', 'cache_creation_input_tokens', 'cache_read_input_tokens')) {
            $v = [long]0
            if ([long]::TryParse([string](Get-CtProp $u $k '0'), [ref]$v)) { $sum += $v }
        }
        return $sum
    }
    return [long]0
}

function Get-ClaudeLastMessage($Ctx, $Conv) {
    $rec = $Conv.record
    $res = $null
    try { $res = Read-CtJson ([string](Get-CtProp $rec 'stdout' '')) } catch { $res = $null }
    $exitTxt = Read-CtText ([string](Get-CtProp $rec 'exit_file' ''))
    $exitCode = ''
    if ($exitTxt -match 'exit=(-?\d+)') { $exitCode = $Matches[1] }
    $text = ''; $source = ''
    # Recency decides the source: a transcript written after the headless turn ended (result.json / exit.txt)
    # means the session was resumed (e.g. Xel answered with `claude -r <id>`); its newest reply is the current
    # state, and the headless turn's subtype / is_error / exit no longer describe it.
    $resumed = $false
    $tr = [string]$Conv.transcript
    if ($tr -and (Test-Path -LiteralPath $tr -PathType Leaf)) {
        $tt = (Get-Item -LiteralPath $tr).LastWriteTimeUtc
        $headEnd = $null
        foreach ($f in @([string](Get-CtProp $rec 'stdout' ''), [string](Get-CtProp $rec 'exit_file' ''))) {
            if ($f -and (Test-Path -LiteralPath $f -PathType Leaf)) {
                $t = (Get-Item -LiteralPath $f).LastWriteTimeUtc
                if ($null -eq $headEnd -or $t -gt $headEnd) { $headEnd = $t }
            }
        }
        if ($null -ne $headEnd -and $tt -gt $headEnd) {
            $text = Get-CtTranscriptLastText $tr
            if ($text) { $source = 'transcript (resumed after the headless turn)'; $resumed = $true }
        }
    }
    if (-not $text -and $res) {
        $text = [string](Get-CtProp $res 'result' '')
        if ($text) { $source = 'result.json' }
    }
    if (-not $text) {
        $text = Get-CtTranscriptLastText $tr
        if ($text) { $source = 'transcript' }
    }
    if ($resumed) {
        return [pscustomobject]@{
            Text = $text; Source = $source; Subtype = 'resumed'; IsError = ''; Terminal = ''; CostUsd = ''; ExitCode = ''
        }
    }
    if (-not $text) {
        $err = Read-CtText ([string](Get-CtProp $rec 'stderr' ''))
        if ($err.Trim()) {
            if ($err.Length -gt 4000) { $err = $err.Substring(0, 4000) }
            $text = "(no assistant message; worker stderr follows)`n$err"
            $source = 'stderr'
        }
    }
    if (-not $text -and $exitTxt) { $text = "(no assistant message; host wrote: $($exitTxt.Trim()))"; $source = 'exit.txt' }
    return [pscustomobject]@{
        Text     = $text
        Source   = $source
        Subtype  = [string](Get-CtProp $res 'subtype' '')
        IsError  = if ($res) { [string](Get-CtProp $res 'is_error' '') } else { '' }
        Terminal = [string](Get-CtProp $res 'terminal_reason' '')
        CostUsd  = [string](Get-CtProp $res 'total_cost_usd' '')
        ExitCode = $exitCode
    }
}

function Write-ClaudeLastMessageFile($Ctx, $Conv) {
    $m = Get-ClaudeLastMessage $Ctx $Conv
    $path = Join-Path (Get-CtSessionDir $Ctx $Conv.id) 'last-message.md'
    $body = New-Object 'System.Collections.Generic.List[string]'
    $body.Add("# Last worker message - Claude session $($Conv.id)")
    $body.Add('')
    $body.Add("- lane: $($Conv.lane) | source: $($m.Source) | subtype: $($m.Subtype) | is_error: $($m.IsError) | terminal: $($m.Terminal) | exit: $($m.ExitCode) | cost_usd: $($m.CostUsd)")
    $body.Add("- transcript: $($Conv.transcript)")
    $body.Add('')
    $body.Add('---')
    $body.Add('')
    $body.Add($m.Text)
    Write-CtText $path (($body -join "`r`n") + "`r`n")
    return [pscustomobject]@{ Path = $path; Message = $m }
}

function Get-ClaudeEvaluatorArgv($Ctx, [string]$SessionId, [switch]$Resume) {
    # argv for the headless evaluator (claude-orch-run.ps1). The prompt goes in on stdin, never as an argument,
    # so the variadic list options (--allowedTools / --disallowedTools / --add-dir) cannot swallow it.
    # -Resume (claude-orch-run.ps1 -ReuseEvaluator only): continue the run's own previous evaluator session.
    $cfg = $Ctx.Config
    $e = Get-CtProp $cfg 'evaluator' $null
    $argv = New-Object 'System.Collections.Generic.List[string]'
    foreach ($a in @(Get-CtProp $cfg 'claude_prefix_args' @())) { if ($null -ne $a) { $argv.Add([string]$a) } }
    $model = [string](Get-CtProp $e 'model' 'claude-sonnet-5-5')
    $sidOpt = if ($Resume) { '--resume' } else { '--session-id' }
    foreach ($a in @('-p', $sidOpt, $SessionId, '--output-format', 'json', '--model', $model, '--name', 'agentops-claude-orch-eval')) { $argv.Add($a) }
    foreach ($a in @(Get-CtProp $e 'permission_args' @())) { if ($null -ne $a) { $argv.Add([string]$a) } }
    $budget = [double](Get-CtProp $e 'max_budget_usd' 0)
    if ($budget -gt 0) { $argv.Add('--max-budget-usd'); $argv.Add($budget.ToString([System.Globalization.CultureInfo]::InvariantCulture)) }
    $allowed = @(Get-CtProp $e 'allowed_tools' @() | Where-Object { $_ })
    if ($allowed.Count -gt 0) { $argv.Add('--allowedTools'); foreach ($a in $allowed) { $argv.Add([string]$a) } }
    $denied = @(Get-CtProp $e 'disallowed_tools' @() | Where-Object { $_ })
    if ($denied.Count -gt 0) { $argv.Add('--disallowedTools'); foreach ($a in $denied) { $argv.Add([string]$a) } }
    $dirs = @(Get-CtProp $e 'add_dirs' @() | Where-Object { $_ })
    if ($dirs.Count -gt 0) { $argv.Add('--add-dir'); foreach ($a in $dirs) { $argv.Add([string]$a) } }
    return ,$argv.ToArray()
}

function Get-CtRunnerClass($Ctx, [int]$ProcId, [long]$Ticks, [string]$Lane) {
    # What a live pids.txt entry really is, from the process's OWN command line (pids.txt is a lane file the
    # evaluator could once edit, and a PID line proves nothing about the program behind it):
    #   ours       = powershell.exe -File ...\lane-run.ps1 ... -Spec <Ops>\lanes\<Lane>\out\<file>
    #   foreign    = anything else (another lane, a prefix lane, another program): never killed, never listed
    #   unverified = alive but its command line cannot be read: never killed, listed as left running
    #   gone       = exited (or its PID was reused) while being checked
    # The command line is read AFTER pids.txt, and the PID + start ticks are checked again after the read, so the
    # line read belongs to the process that has these start ticks (a live PID is never reused).
    $cl = $null
    try {
        $cim = @(Get-CimInstance -ClassName Win32_Process -Filter "ProcessId = $ProcId" -ErrorAction Stop)
        if ($cim.Count -gt 0) { $cl = [string]$cim[0].CommandLine }
    } catch { $cl = $null }
    if (-not (Test-CtPidIdentity $ProcId $Ticks)) { return 'gone' }
    if (-not $cl) { return 'unverified' }
    $a = ConvertFrom-CtArgLine $cl   # returns the string[] as one object (no @(): that would nest it)
    if ($a.Count -lt 1 -or (Get-CtSafeLeaf $a[0]) -ine 'powershell.exe') { return 'foreign' }
    $fi = -1
    for ($k = 1; $k -lt $a.Count; $k++) { if ($a[$k] -ieq '-File') { $fi = $k; break } }
    if ($fi -lt 0 -or $fi + 1 -ge $a.Count) { return 'foreign' }
    if ((Get-CtSafeLeaf $a[$fi + 1]) -ine 'lane-run.ps1') { return 'foreign' }
    $spec = ''
    for ($k = $fi + 2; $k -lt $a.Count - 1; $k++) { if ($a[$k] -ieq '-Spec') { $spec = $a[$k + 1]; break } }
    if (-not $spec) { return 'foreign' }
    $specDir = ''
    try { $specDir = Get-CtNormPath (Split-Path -Parent ([System.IO.Path]::GetFullPath($spec))) } catch { return 'foreign' }
    if ($specDir -ne (Get-CtNormPath (Join-Path $Ctx.Ops "lanes\$Lane\out"))) { return 'foreign' }
    return 'ours'
}

function Get-CtSafeLeaf([string]$Path) {
    # File name of a command-line token; '' for a token that is not a valid path (PS 5.1 GetFileName throws on
    # | < > " - measured: one crafted pids.txt line crashed -StopSession and every scheduled tick)
    try { return [System.IO.Path]::GetFileName($Path) } catch { return '' }
}

function Get-CtRunnerWindowEnd($Rec, $Ctx = $null) {
    # Runners belong to a session only while it ran. The end is ALWAYS bounded once it is not alive: exit.txt
    # (normal end), else ended_ticks (written by -StopSession, whose taskkill means exit.txt never comes), else
    # the last write of the files only the host and worker write (a reboot or crash). Never 'open forever':
    # that counted every later runner on the lane, Xel's included, as this session's.
    if ((Test-CtHostAlive $Rec) -or (Test-CtWorkerAlive $Rec) -or (Test-CtLaunchPending $Rec)) { return [long]::MaxValue }
    $ex = [string](Get-CtProp $Rec 'exit_file' '')
    if ($ex -and (Test-Path -LiteralPath $ex -PathType Leaf)) { return (Get-Item -LiteralPath $ex).LastWriteTimeUtc.Ticks }
    $et = [long](Get-CtProp $Rec 'ended_ticks' 0)
    if ($et -gt 0) { return $et }
    $end = [long](Get-CtProp $Rec 'launched_ticks' 0)
    if ($ex) {
        $dir = Split-Path -Parent $ex
        foreach ($n in @('host.json', 'worker.json', 'result.json', 'stderr.txt')) {
            $p = Join-Path $dir $n
            if (Test-Path -LiteralPath $p -PathType Leaf) { $t = (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks; if ($t -gt $end) { $end = $t } }
        }
    }
    $sid = [string](Get-CtProp $Rec 'id' '')
    $work = [string](Get-CtProp $Rec 'work' '')
    if ($null -ne $Ctx -and $sid) {
        $tr = Get-ClaudeTranscriptPath $Ctx $sid $work
        if ($tr -and (Test-Path -LiteralPath $tr -PathType Leaf)) {
            $tt = (Get-Item -LiteralPath $tr).LastWriteTimeUtc.Ticks
            if ($tt -gt $end) { $end = $tt }
        }
    }
    return $end
}

function Get-CtLaneRunners($Ctx, $Rec, [switch]$AnyTime) {
    # lane-run.ps1 runners are created through Win32_Process.Create, so they are in no tree and no job of ours.
    # They are registered in <LANE>\out\pids.txt as pid<TAB>startTimeUtcTicks<TAB>tag<TAB>time. This session's =
    # alive with the SAME start ticks, started inside the session's window [launch, end] (Get-CtRunnerWindowEnd),
    # AND, by its own command line, lane-run.ps1 for this lane (Get-CtRunnerClass). Returns 'ours' and
    # 'unverified', each PID+ticks once. -AnyTime drops the window: every live runner of the lane (for "is
    # anything running there" checks; never for killing).
    $out = New-Object 'System.Collections.Generic.List[object]'
    $lane = [string](Get-CtProp $Rec 'lane' '')
    $lt = [long](Get-CtProp $Rec 'launched_ticks' 0)
    if (-not $lane -or $lane -notmatch '^[A-Za-z0-9._-]+\z' -or $lt -le 0) { return $out }
    $end = Get-CtRunnerWindowEnd $Rec $Ctx
    $seen = New-Object 'System.Collections.Generic.HashSet[string]'
    $pf = Join-Path $Ctx.Ops "lanes\$lane\out\pids.txt"
    foreach ($l in ((Read-CtText $pf) -split "`r?`n")) {
        $f = $l -split "`t"
        if ($f.Count -lt 2) { continue }
        $rp = 0; $rt = [long]0
        if (-not [int]::TryParse($f[0], [ref]$rp) -or -not [long]::TryParse($f[1], [ref]$rt)) { continue }
        if (-not $AnyTime -and ($rt -lt $lt -or $rt -gt $end)) { continue }
        if (-not $seen.Add("$rp`t$rt")) { continue }   # a repeated line is one runner, not two
        if (-not (Test-CtPidIdentity $rp $rt)) { continue }
        $cls = Get-CtRunnerClass $Ctx $rp $rt $lane
        if ($cls -ne 'ours' -and $cls -ne 'unverified') { continue }
        $out.Add([pscustomobject]@{ Pid = $rp; Ticks = $rt; Tag = $(if ($f.Count -ge 3) { $f[2] } else { '' }); Class = $cls })
    }
    return $out
}

function Invoke-CtTaskkill([int]$ProcessId) {
    # The ONE way this mirror calls taskkill. On Windows PowerShell 5.1, a native stderr line under
    # ErrorActionPreference=Stop throws (measured: NativeCommandError) and can cut taskkill off before it reaches
    # the root, e.g. when a child exits by itself mid-kill ("could not be terminated"). EAP is scoped to this
    # function, so taskkill's ERROR lines are only text here; callers judge success by liveness, never by them.
    $ErrorActionPreference = 'Continue'
    $o = @(& taskkill.exe /PID $ProcessId /T /F 2>&1 | ForEach-Object { [string]$_ })
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Out = $o }
}

function Stop-CtIdentityTree([int]$ProcessId, [long]$Ticks) {
    # Kill by identity (PID + start ticks), confirm by liveness, retry the root once if it survived.
    for ($attempt = 0; $attempt -lt 2; $attempt++) {
        if (-not (Test-CtPidIdentity $ProcessId $Ticks)) { return $true }
        $null = Invoke-CtTaskkill $ProcessId
        for ($i = 0; $i -lt 100; $i++) {
            if (-not (Test-CtPidIdentity $ProcessId $Ticks)) { return $true }
            [System.Threading.Thread]::Sleep(50)
        }
    }
    return $false
}

function Stop-ClaudeSession($Ctx, [string]$Id) {
    # Rule K: kills only what this mirror launched for this session, each identified by PID + start time:
    # the host tree, an orphaned worker (host gone), and this session's lane-run runners (Get-CtLaneRunners:
    # bound by their own command line and by the session's time window). Refuses an archived session and one
    # Xel holds. Returns what was stopped and what is still alive (measured after the kills).
    $rec = Read-ClaudeSessionRec $Ctx $Id
    if ($null -eq $rec) { throw "Unknown Claude mirror session: $Id" }
    # A refusal kills nothing, but its PROCESSES line is still MEASURED: this session's live runners (its window)
    # are reported as left running, never a fixed '0 left running'
    $listOnly = {
        $n = New-Object 'System.Collections.Generic.List[string]'
        foreach ($r in (Get-CtLaneRunners $Ctx $rec)) { if ($r.Class -eq 'ours') { $n.Add("lane-run $($r.Tag) $($r.Pid)") } else { $n.Add("unverified lane-run $($r.Tag) $($r.Pid)") } }
        $n.ToArray()   # unrolled; the caller collects with @()
    }
    # An archived (closed / handed-off) session is refused: its successor may share the lane
    if ([bool](Get-CtProp $rec 'archived' $false)) { return [pscustomobject]@{ Result = 'archived'; Pid = 0; Stopped = @(); Left = @(& $listOnly) } }
    $h = Get-CtHostIdentity $rec
    $w = Get-CtWorkerIdentity $rec
    $hostAlive = Test-CtPidIdentity $h.Pid $h.Ticks
    $workerAlive = Test-CtPidIdentity $w.Pid $w.Ticks
    # Xel holds the session (claude -r, or a resume visible in the transcript): nothing of it is killed, runners
    # included - checked BEFORE any runner is added
    if (-not $hostAlive -and -not $workerAlive) {
        $held = Test-CtInteractive $Ctx $Id
        if (-not $held) { $held = Test-CtResumedRecently $Ctx $rec (Get-ClaudeTranscriptPath $Ctx $Id ([string](Get-CtProp $rec 'work' ''))) }
        if ($held) { return [pscustomobject]@{ Result = 'interactive'; Pid = 0; Stopped = @(); Left = @(& $listOnly) } }
    }
    $targets = New-Object 'System.Collections.Generic.List[object]'
    $unverified = New-Object 'System.Collections.Generic.List[string]'
    if ($hostAlive) { $targets.Add([pscustomobject]@{ Name = "host $($h.Pid)"; Pid = $h.Pid; Ticks = $h.Ticks }) }
    if ($workerAlive) { $targets.Add([pscustomobject]@{ Name = "worker $($w.Pid)"; Pid = $w.Pid; Ticks = $w.Ticks }) }
    foreach ($r in (Get-CtLaneRunners $Ctx $rec)) {
        if ($r.Class -eq 'ours') { $targets.Add([pscustomobject]@{ Name = "lane-run $($r.Tag) $($r.Pid)"; Pid = $r.Pid; Ticks = $r.Ticks }) }
        else { $unverified.Add("unverified lane-run $($r.Tag) $($r.Pid)") }   # never killed on a guess
    }
    if ($targets.Count -eq 0 -and $unverified.Count -eq 0) {
        return [pscustomobject]@{ Result = 'not-running'; Pid = 0; Stopped = @(); Left = @() }
    }
    $stopped = New-Object 'System.Collections.Generic.List[string]'
    $left = New-Object 'System.Collections.Generic.List[string]'
    foreach ($t in $targets) {
        if (Stop-CtIdentityTree $t.Pid $t.Ticks) { $stopped.Add($t.Name) } else { $left.Add($t.Name) }
    }
    foreach ($u in $unverified) { $left.Add($u) }
    # taskkill /F means the host never writes exit.txt: record when this session ended, so its runner window
    # closes here and later runners on the lane (Xel's, a successor's) are never counted as its own
    $exf = [string](Get-CtProp $rec 'exit_file' '')
    if (($hostAlive -or $workerAlive) -and -not ($exf -and (Test-Path -LiteralPath $exf -PathType Leaf))) {
        $rec | Add-Member -NotePropertyName 'ended_ticks' -NotePropertyValue ([DateTime]::UtcNow.Ticks) -Force
        Write-CtJson (Join-Path (Get-CtSessionDir $Ctx $Id) 'session.json') $rec
    }
    return [pscustomobject]@{
        Result  = if ($left.Count -eq 0) { 'stopped' } else { 'stop-failed' }
        Pid     = $h.Pid
        Stopped = @($stopped)
        Left    = @($left)
    }
}

function Get-ClaudeLiveProcessNames($Ctx, $Conv) {
    # For PROCESSES lines: what of this session is alive, by recorded identity (host / orphaned worker / runners)
    $names = New-Object 'System.Collections.Generic.List[string]'
    $rec = $Conv.record
    $h = Get-CtHostIdentity $rec; $w = Get-CtWorkerIdentity $rec
    if (Test-CtPidIdentity $h.Pid $h.Ticks) { $names.Add("host $($h.Pid)") }
    elseif (Test-CtPidIdentity $w.Pid $w.Ticks) { $names.Add("orphaned worker $($w.Pid)") }
    foreach ($r in (Get-CtLaneRunners $Ctx $rec)) {
        if ($r.Class -eq 'ours') { $names.Add("lane-run $($r.Pid)") } else { $names.Add("unverified lane-run $($r.Pid)") }
    }
    return $names.ToArray()
}
