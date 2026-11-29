
# ============================================
# SHADOWBURN V2 - EXPORT COMPLET DU CODE SOURCE
# Compatible Windows PowerShell 5.1
# ============================================

$Root = $PSScriptRoot
$OutputFile = Join-Path $Root "SHADOWBURN_SOURCE_COMPLET.txt"

# Dossiers à ignorer
$ExcludedDirs = @(
    ".git",
    ".gradle",
    ".dart_tool",
    ".idea",
    ".vscode",
    "build",
    ".kotlin",
    "node_modules",
    "Pods"
)

# Extensions à exporter
$Extensions = @(
    ".dart",
    ".kt",
    ".java",
    ".xml",
    ".gradle",
    ".kts",
    ".properties",
    ".yaml",
    ".yml",
    ".json",
    ".html",
    ".css",
    ".js",
    ".ts",
    ".txt",
    ".md",
    ".toml",
    ".pro",
    ".sh",
    ".bat",
    ".sql",
    ".swift",
    ".plist"
)

# Fichiers de configuration spécifiques
$SpecialFiles = @(
    "pubspec.yaml",
    "AndroidManifest.xml",
    "gradle.properties",
    "settings.gradle.kts",
    "build.gradle.kts",
    "gradle-wrapper.properties"
)

# Fichiers sensibles à exclure
$SensitiveNames = @(
    "google-services.json",
    ".env",
    ".env.local",
    "key.properties"
)

$SensitiveExtensions = @(
    ".jks",
    ".keystore",
    ".p12",
    ".pem",
    ".pfx",
    ".key"
)

Write-Host "======================================" -ForegroundColor Cyan
Write-Host "       SHADOWBURN SOURCE EXPORT       " -ForegroundColor Cyan
Write-Host "======================================" -ForegroundColor Cyan

# Supprime l'ancien export
if (Test-Path $OutputFile) {
    Remove-Item $OutputFile -Force
}

$Files = Get-ChildItem -Path $Root -Recurse -File | Where-Object {

    $File = $_
    $RelativePath = $File.FullName.Substring($Root.Length)

    $Excluded = $false

    foreach ($Dir in $ExcludedDirs) {
        if ($RelativePath -match "(^|[\\/])$([regex]::Escape($Dir))([\\/]|$)") {
            $Excluded = $true
            break
        }
    }

    $IsSensitive = (
        $SensitiveNames -contains $File.Name -or
        $SensitiveExtensions -contains $File.Extension.ToLower()
    )

    $Allowed = (
        $Extensions -contains $File.Extension.ToLower() -or
        $SpecialFiles -contains $File.Name
    )

    -not $Excluded -and
    -not $IsSensitive -and
    $Allowed -and
    $File.FullName -ne $OutputFile
}

$Count = 0

# UTF-8 avec BOM pour une bonne compatibilité PowerShell 5.1
$Encoding = New-Object System.Text.UTF8Encoding($true)

$Writer = New-Object System.IO.StreamWriter(
    $OutputFile,
    $false,
    $Encoding
)

try {

    $Writer.WriteLine("==============================================")
    $Writer.WriteLine("SHADOWBURN V2 - SOURCE COMPLETE")
    $Writer.WriteLine("Date : $(Get-Date)")
    $Writer.WriteLine("==============================================")
    $Writer.WriteLine()

    foreach ($File in $Files) {

        $RelativePath = $File.FullName.Substring($Root.Length + 1)

        Write-Host "Export : $RelativePath" -ForegroundColor Green

        $Writer.WriteLine()
        $Writer.WriteLine("##################################################")
        $Writer.WriteLine("FICHIER : $RelativePath")
        $Writer.WriteLine("##################################################")
        $Writer.WriteLine()

        try {
            $Content = [System.IO.File]::ReadAllText($File.FullName)
            $Writer.WriteLine($Content)
        }
        catch {
            $Writer.WriteLine("[ERREUR DE LECTURE : $($_.Exception.Message)]")
        }

        $Count++
    }

    $Writer.WriteLine()
    $Writer.WriteLine("==============================================")
    $Writer.WriteLine("FIN DE L'EXPORT")
    $Writer.WriteLine("TOTAL FICHIERS : $Count")
    $Writer.WriteLine("==============================================")

}
finally {
    $Writer.Close()
}

Write-Host ""
Write-Host "======================================" -ForegroundColor Cyan
Write-Host "EXPORT TERMINE !" -ForegroundColor Green
Write-Host "Fichiers exportes : $Count" -ForegroundColor Yellow
Write-Host "======================================" -ForegroundColor Cyan
Write-Host "Fichier : $OutputFile" -ForegroundColor White

Invoke-Item $OutputFile
