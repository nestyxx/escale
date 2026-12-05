<#
.SYNOPSIS  Construit Escale.exe : UN SEUL fichier, clé publique SSH intégrée, prêt à lancer par le client.
.EXAMPLE   .\build.ps1 -PublicKeyFile $HOME\.ssh\escale.pub
           .\build.ps1 -PublicKeyFile .\escale.pub -SignWithThumbprint <empreinte du certificat>
Prérequis : module ps2exe (Install-Module ps2exe -Scope CurrentUser). Aucune clé privée n'est jamais lue.
#>
param(
    [Parameter(Mandatory)][string]$PublicKeyFile,
    [string]$Version = '0.1.0',
    [string]$SignWithThumbprint,
    [string]$OutDir = (Join-Path $PSScriptRoot 'dist')
)
$ErrorActionPreference = 'Stop'
$raw = Get-Content $PublicKeyFile -Raw
if ($raw -match 'PRIVATE KEY') { throw 'Clé PRIVÉE refusée : donnez le .pub.' }
$line = ($raw -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1).Trim()
if ($line -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp\d+)\s+[A-Za-z0-9+/=]+') { throw 'Clé publique invalide.' }
$parts = $line -split '\s+'; $pub = "$($parts[0]) $($parts[1])"
if (-not (Get-Module -ListAvailable ps2exe)) { throw 'Module ps2exe absent : Install-Module ps2exe -Scope CurrentUser' }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$tmp = Join-Path $env:TEMP "escale-build-$([guid]::NewGuid().ToString('N')).ps1"
try {
    $src = Get-Content (Join-Path $PSScriptRoot 'Escale.ps1') -Raw -Encoding UTF8
    $n = [regex]::Matches($src, "\`$Script:EmbeddedPublicKey = ''").Count
    if ($n -ne 1) { throw 'Marqueur EmbeddedPublicKey introuvable.' }
    $src = $src.Replace("`$Script:EmbeddedPublicKey = ''", "`$Script:EmbeddedPublicKey = '$pub'")
    Set-Content -Path $tmp -Value $src -Encoding UTF8
    $exe = Join-Path $OutDir 'Escale.exe'
    Invoke-PS2EXE -InputFile $tmp -OutputFile $exe -requireAdmin -noConsole -title 'Escale' -company 'Arobase' -product 'Escale' -version $Version
    if ($SignWithThumbprint) {
        $cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My | Where-Object Thumbprint -eq $SignWithThumbprint | Select-Object -First 1
        if (-not $cert) { throw 'Certificat introuvable.' }
        Set-AuthenticodeSignature -FilePath $exe -Certificate $cert -TimestampServer 'http://timestamp.digicert.com' | Out-Null
    } else { Write-Warning 'Exe NON signé : SmartScreen/antivirus peuvent réagir (acceptable pour les tests).' }
    $h = (Get-FileHash $exe -Algorithm SHA256).Hash.ToLower()
    "$h  Escale.exe" | Set-Content (Join-Path $OutDir 'Escale.exe.sha256')
    "OK : $exe`nSHA-256 : $h"
} finally { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
