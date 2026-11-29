param(
    [string]$OutFile = ".\bundle_context.txt",
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Paths
)

$sb = [System.Text.StringBuilder]::new()
$timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

if (-not $Paths -or $Paths.Count -eq 0) {
    $clipText = Get-Clipboard -Raw -ErrorAction SilentlyContinue
    if (-not [string]::IsNullOrWhiteSpace($clipText)) {
        [void]$sb.AppendLine("==================================================")
        [void]$sb.AppendLine("CLIPBOARD CAPTURE : $timestamp")
        [void]$sb.AppendLine("==================================================")
        [void]$sb.AppendLine($clipText)
        [void]$sb.AppendLine("")
    } else {
        Write-Error "No file paths provided and clipboard is empty."
        exit 1
    }
} else {
    foreach ($p in $Paths) {
        if (-not (Test-Path -LiteralPath $p)) {
            [void]$sb.AppendLine("==================================================")
            [void]$sb.AppendLine("MISSING PATH : $p | $timestamp")
            [void]$sb.AppendLine("==================================================")
            [void]$sb.AppendLine("")
            continue
        }
        $resolved = (Resolve-Path -LiteralPath $p).Path
        $raw = [System.IO.File]::ReadAllText($resolved, [System.Text.UTF8Encoding]::new($false))
        [void]$sb.AppendLine("==================================================")
        [void]$sb.AppendLine("FILE : $resolved | $timestamp")
        [void]$sb.AppendLine("==================================================")
        [void]$sb.AppendLine($raw)
        [void]$sb.AppendLine("")
    }
}

$chunk = $sb.ToString()
$fullOutPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)

$existing = ""
if (Test-Path -LiteralPath $fullOutPath) {
    $existing = [System.IO.File]::ReadAllText($fullOutPath, $utf8NoBom)
}
[System.IO.File]::WriteAllText($fullOutPath, $existing + $chunk, $utf8NoBom)
Set-Clipboard -Value $chunk

Write-Host "Appended to $fullOutPath and copied $($chunk.Length) chars to clipboard."