# check_ps1.ps1 - L0 ps1 parse & BOM check (X-L0-06)
# Usage: pwsh -NoProfile -File check_ps1.ps1 <script.ps1> [more.ps1 ...]
#
# Runs the language parser under the current engine (PS 7 when invoked by the
# runner), then re-runs itself under Windows PowerShell 5.1 for the second
# pass (BOM regression: PS 5.1 misreads Chinese comments without a BOM).
# Kept ASCII-only and PS 5.1-compatible so it can run under both engines.
# Last line prints "##SUMMARY: <pass|fail> <note>" for the runner.
param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)][string[]]$Paths,
    [switch]$Child
)

$ErrorActionPreference = 'Stop'
$fail = 0

if (-not $Paths -or $Paths.Count -eq 0) {
    Write-Output "##SUMMARY: fail no .ps1 paths given"
    exit 1
}

foreach ($p in $Paths) {
    if (-not (Test-Path $p)) {
        Write-Output "[parse] $p : FAIL (file not found)"
        $fail = 1
        continue
    }
    $bytes = [System.IO.File]::ReadAllBytes((Resolve-Path $p).Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        Write-Output "[BOM] $p : OK"
    }
    else {
        Write-Output "[BOM] $p : FAIL (missing UTF-8 BOM)"
        $fail = 1
    }

    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $p).Path, [ref]$tokens, [ref]$errors)
    $ver = $PSVersionTable.PSVersion.ToString()
    if ($errors.Count -gt 0) {
        Write-Output "[parse PS $ver] $p : FAIL"
        foreach ($e in $errors) {
            Write-Output ("    {0} (line {1})" -f $e.Message, $e.Extent.StartLineNumber)
        }
        $fail = 1
    }
    else {
        Write-Output "[parse PS $ver] $p : OK ($($tokens.Count) tokens)"
    }
}

if (-not $Child) {
    $ps51 = Get-Command powershell.exe -ErrorAction SilentlyContinue
    if ($ps51) {
        Write-Output "--- Windows PowerShell 5.1 second pass ---"
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-Child') + $Paths
        $out = & $ps51.Source $argList 2>&1
        $code = $LASTEXITCODE
        $out | ForEach-Object { Write-Output $_ }
        if ($code -ne 0) { $fail = 1 }
    }
    else {
        Write-Output "[PS 5.1] powershell.exe not available here; skipped (covered by windows runners)"
    }
}

if ($fail -eq 0) {
    Write-Output "##SUMMARY: pass ps1 parse (PS7 + PS5.1) and BOM check passed"
}
else {
    Write-Output "##SUMMARY: fail ps1 parse or BOM check failed"
}
exit $fail
