# Construit le plug-in Claude « arobase-support » à partir du skill (source unique : claude-side/skill/support-arobase).
# Sortie : dist/arobase-support-<version>.zip  (structure : .claude-plugin/plugin.json + skills/support-arobase/…)
# Mise à jour chez les techniciens : supprimer l'ancien plug-in, importer le nouveau zip, lancer Test-EscaleSkill.
param([string]$Sortie = (Join-Path $PSScriptRoot '..\dist'))
$ErrorActionPreference = 'Stop'
$skill = Join-Path $PSScriptRoot '..\claude-side\skill\support-arobase'
$version = (Get-Content (Join-Path $skill 'VERSION') -Raw).Trim()
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('plugin-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$racine = Join-Path $tmp 'arobase-support'
New-Item -ItemType Directory -Force (Join-Path $racine '.claude-plugin'), (Join-Path $racine 'skills') | Out-Null
Copy-Item $skill (Join-Path $racine 'skills\support-arobase') -Recurse
$manifeste = [ordered]@{
  name        = 'arobase-support'
  version     = $version
  description = "Dépannage à distance d'un PC client Windows avec Escale (code à 6 chiffres) et Fixit, avec rapport PDF de fin d'intervention."
  author      = [ordered]@{ name = 'Arobase SAS'; url = 'https://arobase.alsace' }
  homepage    = 'https://github.com/nestyxx/escale'
  license     = 'MIT'
}
[IO.File]::WriteAllText((Join-Path $racine '.claude-plugin\plugin.json'), ($manifeste | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding $false))
New-Item -ItemType Directory -Force $Sortie | Out-Null
$zip = Join-Path (Resolve-Path $Sortie) "arobase-support-$version.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
# Zip écrit à la main : noms d'entrées avec « / » (Compress-Archive de PowerShell 5.1 met des « \ », illisibles hors Windows).
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$fs = [IO.File]::Create($zip)
$arch = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
try {
  $base = (Resolve-Path $racine).Path.TrimEnd('\') + '\'
  Get-ChildItem $racine -Recurse -File -Force | ForEach-Object {
    $nom = $_.FullName.Substring($base.Length).Replace('\', '/')
    [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($arch, $_.FullName, $nom, [IO.Compression.CompressionLevel]::Optimal)
  }
} finally { $arch.Dispose(); $fs.Dispose() }
Remove-Item $tmp -Recurse -Force
# Contrôles : manifeste lisible, SKILL.md présent, aucun secret ni configuration de technicien embarqué.
Add-Type -AssemblyName System.IO.Compression.FileSystem
$z = [IO.Compression.ZipFile]::OpenRead($zip)
try {
  $noms = $z.Entries | ForEach-Object { $_.FullName }
  foreach ($attendu in '.claude-plugin/plugin.json', 'skills/support-arobase/SKILL.md', 'skills/support-arobase/Escale-Session.ps1') { if ($noms -notcontains $attendu) { throw "absent du plug-in : $attendu" } }
  $interdits = $noms | Where-Object { $_ -match 'config\.json$|\.key$|id_ed25519|\.pem$' }
  if ($interdits) { throw "fichier sensible dans le plug-in : $($interdits -join ', ')" }
  "$($noms.Count) fichiers, version $version"
} finally { $z.Dispose() }
$zip
