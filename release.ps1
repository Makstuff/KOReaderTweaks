param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [string]$Notes = ""
)

$ErrorActionPreference = "Stop"
$Version = $Version.TrimStart("v", "V")
$Tag = "v$Version"
$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $RepoRoot

# 1. Bump version in _meta.lua and makstuff_settings.lua
(Get-Content "$RepoRoot\makstuff.koplugin\_meta.lua" -Raw) -replace 'version\s*=\s*"[^"]+"', "version = `"$Version`"" | Set-Content "$RepoRoot\makstuff.koplugin\_meta.lua" -NoNewline
(Get-Content "$RepoRoot\makstuff.koplugin\makstuff_settings.lua" -Raw) -replace 'local VERSION = "[^"]+"', "local VERSION = `"$Version`"" | Set-Content "$RepoRoot\makstuff.koplugin\makstuff_settings.lua" -NoNewline

# 2. Build makstuff.koplugin.zip
New-Item -ItemType Directory -Path "$RepoRoot\dist" -Force | Out-Null
$ZipPath = "$RepoRoot\dist\makstuff.koplugin.zip"
Remove-Item $ZipPath -Force -ErrorAction SilentlyContinue
Compress-Archive -Path "$RepoRoot\makstuff.koplugin" -DestinationPath $ZipPath -Force

$ZipInfo = Get-Item $ZipPath
$ZipSize = $ZipInfo.Length
$ZipHash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$ReadmeHash = (Get-FileHash -Path "$RepoRoot\makstuff.koplugin\README.md" -Algorithm SHA256).Hash.ToLowerInvariant()
$NowIso = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")

# 3. Update versions.json (prepend new release, preserving history)
$VersionsPath = "$RepoRoot\versions.json"
$Releases = @()
if (Test-Path $VersionsPath) {
    $Existing = Get-Content $VersionsPath -Raw | ConvertFrom-Json
    $Releases = @($Existing.releases | Where-Object { $_.tag_name -ne $Tag })
}
$NewEntry = [ordered]@{
    tag_name = $Tag
    name     = $Tag
    assets   = @(
        [ordered]@{
            name   = "makstuff.koplugin.zip"
            url    = "https://github.com/Makstuff/KOReaderTweaks/releases/download/$Tag/makstuff.koplugin.zip"
            size   = $ZipSize
            digest = "sha256:$ZipHash"
        }
    )
}
$AllReleases = @($NewEntry) + $Releases
([ordered]@{ releases = $AllReleases } | ConvertTo-Json -Depth 6) | Set-Content $VersionsPath -Encoding UTF8

# 4. Update manifest.json
$Manifest = [ordered]@{
    schema_version = "1"
    repo = [ordered]@{
        id       = "Makstuff"
        name     = "Makstuff"
        url      = "https://makstuff.github.io/KOReaderTweaks/"
        icon_url = "makstuff.koplugin/icon.svg"
    }
    packages = @(
        [ordered]@{
            id           = "makstuff"
            name         = "My ZenOS Extensions"
            version      = $Version
            description  = "Lightweight Kobo & ZenOS plugin: per-picture smart dark-mode image inversion (with automatic white SVG cover sidebar trimming) and clean single-slash page counters."
            author       = "Makstuff"
            category     = "utility"
            platforms    = @("koreader")
            dependencies = @()
            size         = "$ZipSize"
            source       = "https://github.com/Makstuff/KOReaderTweaks"
            source_asset = "makstuff.koplugin.zip"
            source_type  = "release"
            updated_at   = $NowIso
            published_at = $NowIso
            icon_url     = "makstuff.koplugin/icon.svg"
            readme_url   = "makstuff.koplugin/README.md"
            readme_hash  = $ReadmeHash
            versions_url = "versions.json"
        }
    )
}
($Manifest | ConvertTo-Json -Depth 6) | Set-Content "$RepoRoot\manifest.json" -Encoding UTF8

# 5. Commit, tag, push, and publish GitHub Release
git add -A
git commit -m "Release $Tag"
git tag -f -a $Tag -m $Tag
git push origin main
git push -f origin $Tag

$gh = "C:\Program Files\GitHub CLI\gh.exe"
if (-not (Test-Path $gh)) { $gh = "gh" }
if ($Notes -eq "") { $Notes = "Release $Tag of My ZenOS Extensions (makstuff.koplugin)." }
& $gh release create $Tag $ZipPath --title $Tag --notes $Notes
Write-Output "Published $Tag successfully!"
