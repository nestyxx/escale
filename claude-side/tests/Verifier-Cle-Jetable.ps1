# Vérifie que la clé jetable d'une session se charge SANS phrase secrète. Utilisable sous Windows PowerShell 5.1 ET PowerShell 7.x :
#   powershell -NoProfile -File Verifier-Cle-Jetable.ps1 ; pwsh -NoProfile -File Verifier-Cle-Jetable.ps1
# Aucun accès au broker ni au dossier réel du technicien : profil temporaire, réponse du broker simulée.
param([string]$Skill = (Join-Path (Split-Path -Parent $PSScriptRoot) 'skill/support-arobase'))
$ErrorActionPreference = 'Stop'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("escale-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $tmp | Out-Null
$env:USERPROFILE = $tmp
try {
    . (Join-Path $Skill 'Escale-Session.ps1')
    function Get-EscaleConfig { [pscustomobject]@{ brokerUrl = 'https://broker.exemple.test/escale'; token = 'jeton-fictif' } }
    function Invoke-RestMethod { param($Uri, $Method, $ContentType, $Headers, $Body, $TimeoutSec) [pscustomobject]@{ code = '123456'; expiresInSeconds = 900 } }
    $s = New-EscaleSession
    $chk = Start-Process -FilePath ssh-keygen.exe -ArgumentList ('-y -P "" -f "{0}"' -f $s.Key) -Wait -NoNewWindow -PassThru -RedirectStandardOutput (Join-Path $tmp 'chk.txt')
    if ($chk.ExitCode -ne 0) { Write-Output "ECHEC (PowerShell $($PSVersionTable.PSVersion)) : la clé jetable demande une phrase secrète"; exit 1 }
    Write-Output "OK (PowerShell $($PSVersionTable.PSVersion)) : clé jetable sans phrase secrète"
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
