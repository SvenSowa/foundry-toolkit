<#
.SYNOPSIS
    Patches the installed Foundry / AI Toolkit VS Code extension to fix GitHub
    issue microsoft/foundry-toolkit#449 (Anthropic Claude Opus 4.7 / 4.8 fail
    with "max_tokens: Field required" when used through GitHub Copilot Chat).

.DESCRIPTION
    Auto-discovers the installed extension folder
    (ms-windows-ai-studio.windows-ai-studio-*), creates a timestamped backup
    of dist/extension.js, then applies two string replacements to make
    max_tokens fall back to the schema's max value (or 4096) instead of
    being sent as undefined.

    The script is idempotent: if it detects the file is already patched,
    it skips the replacement.

    Supports -WhatIf: when specified no files are written or modified; the
    script reports what it would do and exits.

    A VS Code restart is required after patching for the changes to take
    effect (the extension caches model metadata for ~30s as well).

.PARAMETER ExtensionPath
    Full path to the extension folder. Defaults to the newest
    ms-windows-ai-studio.windows-ai-studio-* folder found under
    %USERPROFILE%\.vscode\extensions. The script aborts if the folder cannot
    be resolved.

.PARAMETER Restore
    Restore the most recent backup instead of applying the patch.

.PARAMETER WhatIf
    Show what would happen without making any changes.

.EXAMPLE
    .\FIX-449-anthropic-max-tokens.ps1
    Apply the patch, auto-discovering the extension folder.

.EXAMPLE
    .\FIX-449-anthropic-max-tokens.ps1 -WhatIf
    Preview what the script would do without modifying any files.

.EXAMPLE
    .\FIX-449-anthropic-max-tokens.ps1 -Restore
    Roll back to the most recent backup created by a previous run.

.EXAMPLE
    .\FIX-449-anthropic-max-tokens.ps1 -ExtensionPath "C:\MyExtensions\ms-windows-ai-studio.windows-ai-studio-1.4.3"
    Apply the patch to a specific extension folder.

.NOTES
    Issue:   https://github.com/microsoft/foundry-toolkit/issues/449
    Tested:  ms-windows-ai-studio.windows-ai-studio v1.4.3
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter()]
    [string]$ExtensionPath = (
        Get-ChildItem (Join-Path $env:USERPROFILE '.vscode\extensions') -Directory `
            -Filter 'ms-windows-ai-studio.windows-ai-studio-*' -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending |
        Select-Object -First 1 -ExpandProperty FullName
    ),

    [Parameter()]
    [switch]$Restore
)

$ErrorActionPreference = 'Stop'

# Helper: returns $true if any VS Code process is currently running
function Test-VSCodeRunning {
    return [bool](Get-Process -ErrorAction SilentlyContinue |
        Where-Object {
            try { $_.MainModule.FileVersionInfo.ProductName -like '*Visual Studio Code*' }
            catch { $false }
        }
    )
}
# --- 1. Validate extension path ---------------------------------------------
if (-not $ExtensionPath) {
    throw "Foundry / AI Toolkit extension not found under $env:USERPROFILE\.vscode\extensions"
}

$jsPath = Join-Path $ExtensionPath 'dist\extension.js'
if (-not (Test-Path $jsPath)) {
    throw "extension.js not found at $jsPath"
}

Write-Host "Extension : $ExtensionPath" -ForegroundColor Cyan
Write-Host "Target    : $jsPath"        -ForegroundColor Cyan

# --- 2. Restore mode --------------------------------------------------------
if ($Restore) {
    $backup = Get-ChildItem -Path (Split-Path $jsPath) -Filter 'extension.js.449.bak*' |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $backup) { throw "No backup file found next to $jsPath" }
    if ($PSCmdlet.ShouldProcess($jsPath, "Restore from backup '$($backup.Name)'")) {
        Copy-Item $backup.FullName $jsPath -Force
        Write-Host "Restored from $($backup.Name)" -ForegroundColor Green
        $vsRunning = Test-VSCodeRunning
        if ($vsRunning) {
            Write-Host ""
            Write-Host "VS Code is currently running. Please fully restart it (close ALL windows)" -ForegroundColor Yellow
            Write-Host "for the restored extension to take effect." -ForegroundColor Yellow
        }
    }
    return
}

# --- 3. Define the two patches ---------------------------------------------
$patches = @(
    @{
        Name = 'Fix 1: AnthropicModel.chat/chatStream max_tokens fallback'
        Old  = 'max_tokens:t.max_tokens,temperature:this.parameterSchema'
        New  = 'max_tokens:t.max_tokens||(this.parameterSchema?.enabled?.find(e=>"max_tokens"===e.name)?.max??4096),temperature:this.parameterSchema'
    },
    @{
        Name = 'Fix 2: provideLanguageModelResponse default->max fallback'
        Old  = 'case"max_tokens":v.max_tokens=void 0!==e.default&&null!==e.default?Number(e.default):void 0;break'
        New  = 'case"max_tokens":v.max_tokens=void 0!==e.default&&null!==e.default?Number(e.default):(void 0!==e.max&&null!==e.max?Number(e.max):void 0);break'
    }
)

# --- 4. Read file (single read, raw) ---------------------------------------
$content = [System.IO.File]::ReadAllText($jsPath)

$alreadyPatched = $true
foreach ($p in $patches) {
    if ($content.Contains($p.Old)) { $alreadyPatched = $false; break }
}
if ($alreadyPatched -and ($content.Contains($patches[0].New) -or $content.Contains($patches[1].New))) {
    Write-Host "extension.js already patched. Nothing to do." -ForegroundColor Yellow
    return
}

# --- 5. Backup --------------------------------------------------------------
$stamp      = Get-Date -Format 'yyyyMMdd-HHmmss'
$backupPath = "$jsPath.449.bak.$stamp"
if ($PSCmdlet.ShouldProcess($backupPath, 'Create backup')) {
    Copy-Item $jsPath $backupPath -Force
    Write-Host "Backup    : $backupPath" -ForegroundColor Green
} else {
    Write-Host "WhatIf    : would create backup $backupPath" -ForegroundColor DarkYellow
}

# --- 6. Apply patches -------------------------------------------------------
$report = @()
foreach ($p in $patches) {
    $occurrences = ([regex]::Matches($content, [regex]::Escape($p.Old))).Count
    if ($occurrences -eq 0) {
        if ($content.Contains($p.New)) {
            $report += [pscustomobject]@{ Patch = $p.Name; Status = 'Already applied'; Count = 0 }
            continue
        }
        throw "Pattern not found for '$($p.Name)'. Extension version may be unsupported."
    }
    $content = $content.Replace($p.Old, $p.New)
    $report += [pscustomobject]@{ Patch = $p.Name; Status = 'Applied'; Count = $occurrences }
}

# --- 7. Write back (UTF-8 no BOM, preserve line endings) -------------------
$report | Format-Table -AutoSize

if ($PSCmdlet.ShouldProcess($jsPath, 'Write patched extension.js')) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($jsPath, $content, $utf8NoBom)

    # --- 8. Summary ---------------------------------------------------------
    Write-Host ""
    $vsRunning = Test-VSCodeRunning
    if ($vsRunning) {
        Write-Host "VS Code is currently running. Please fully restart it (close ALL windows)" -ForegroundColor Yellow
        Write-Host "so the extension reloads and its model cache is cleared." -ForegroundColor Yellow
    } else {
        Write-Host "Done. Launch VS Code — the patched extension will load automatically." -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "To undo: .\FIX-449-anthropic-max-tokens.ps1 -Restore" -ForegroundColor DarkGray
} else {
    Write-Host ""
    Write-Host "WhatIf: no files were modified." -ForegroundColor DarkYellow
}
