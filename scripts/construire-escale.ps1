# Construit dist/Escale.exe (release) avec l'adresse du broker intégrée, le signe, puis VÉRIFIE le résultat.
# L'adresse du broker est lue dans ESCALE_BROKER_URL, sinon dans ~/.arobase-escale/config.json (brokerUrl). Jamais dans le dépôt.
# Signature : AROBASE_SECRETS_DIR et AROBASE_SIGNING_CLIENT_DIR (voir signer.ps1).
$ErrorActionPreference = 'Stop'
$racine = Resolve-Path (Join-Path $PSScriptRoot '..')
if (-not $env:ESCALE_BROKER_URL) {
  $cfg = Join-Path $env:USERPROFILE '.arobase-escale\config.json'
  if (Test-Path $cfg) { $env:ESCALE_BROKER_URL = [string](Get-Content $cfg -Raw | ConvertFrom-Json).brokerUrl }
}
if ($env:ESCALE_BROKER_URL -notmatch '^https://') { throw "Adresse du broker absente : définir ESCALE_BROKER_URL (https://…/escale) ou ~/.arobase-escale/config.json" }
Push-Location (Join-Path $racine 'src-tauri')
try { cargo build --release; if ($LASTEXITCODE) { throw 'cargo build a échoué' } } finally { Pop-Location }
$exe = Join-Path $racine 'dist\Escale.exe'
New-Item -ItemType Directory -Force (Split-Path $exe) | Out-Null
Copy-Item (Join-Path $racine 'src-tauri\target\release\escale.exe') $exe -Force
& (Join-Path $PSScriptRoot 'signer.ps1') $exe
# Contrôles : adresse du broker réellement présente dans l'exe, signature valide, version.
$octets = [IO.File]::ReadAllBytes($exe)
$texte = [Text.Encoding]::ASCII.GetString($octets)
if (-not $texte.Contains($env:ESCALE_BROKER_URL)) { throw "L'adresse du broker n'est pas dans l'exe : build refusé" }
$sig = Get-AuthenticodeSignature $exe
"version  : " + (Get-Item $exe).VersionInfo.FileVersion
"signature: " + $sig.Status
"broker   : intégré (vérifié)"
"SHA-256  : " + (Get-FileHash $exe -Algorithm SHA256).Hash
