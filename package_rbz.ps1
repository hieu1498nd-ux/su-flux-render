param(
  [string]$Version = "1.1.0"
)

$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$OutZip = Join-Path $Root "su_gemini_render-$Version.zip"
$OutRbz = Join-Path $Root "su_gemini_render-$Version.rbz"

if (Test-Path $OutZip) { Remove-Item $OutZip -Force }
if (Test-Path $OutRbz) { Remove-Item $OutRbz -Force }

# Build ZIP with forward-slash relative paths so SketchUp Extension Manager extracts cleanly
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$zip = [System.IO.Compression.ZipFile]::Open($OutRbz, [System.IO.Compression.ZipArchiveMode]::Create)
try {
  $loader = Join-Path $Root "su_gemini_render.rb"
  [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $loader, "su_gemini_render.rb", [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null

  $pluginDir = Join-Path $Root "su_gemini_render"
  Get-ChildItem -Path $pluginDir -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($Root.Length + 1).Replace('\', '/')
    [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $_.FullName, $rel, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
  }
}
finally {
  $zip.Dispose()
}

Write-Host "Built: $OutRbz"
