<#
 Côté TECHNICIEN d'Escale : crée un code à 6 chiffres, attend la connexion du client, ouvre le SSH, nettoie.
 Configuration (hors dépôt) : ~/.arobase-escale/config.json  {"brokerUrl":"https://…/webhook/escale","token":"<jeton technicien>"}
 Fonctions :
   New-EscaleSession   -> crée une paire SSH jetable + un code (valable 15 min) ; renvoie @{Code; Key; Host}
   Wait-EscaleSession  -> attend que le poste « escale-<code> » réponde en SSH (jusqu'à 10 min)
   Invoke-EscaleRemote -> exécute une commande PowerShell sur le poste client (encodée, sortie nettoyée)
   Remove-EscaleSession-> supprime la clé jetable locale (le poste client se nettoie lui-même)
#>
$script:ConfDir = Join-Path $env:USERPROFILE ".arobase-escale"

function Get-EscaleConfig {
  $f = Join-Path $script:ConfDir "config.json"
  if (-not (Test-Path $f)) { throw "Configuration absente : $f (brokerUrl + token). Voir README du dépôt escale." }
  Get-Content $f -Raw | ConvertFrom-Json
}

function New-EscaleSession {
  param([int]$MaxMinutes = 120)
  $c = Get-EscaleConfig
  $dir = Join-Path $script:ConfDir "sessions"; New-Item -ItemType Directory -Force $dir | Out-Null
  $id = [guid]::NewGuid().ToString('N').Substring(0, 8)
  $key = Join-Path $dir "k-$id"
  & ssh-keygen.exe -q -t ed25519 -N '""' -C "escale-$id" -f $key | Out-Null
  $pub = (Get-Content "$key.pub" -Raw).Trim()
  $body = @{ sshPublicKey = $pub; maxMinutes = $MaxMinutes } | ConvertTo-Json -Compress
  $r = Invoke-RestMethod -Uri ($c.brokerUrl.TrimEnd('/') + '/create') -Method Post -ContentType 'application/json' `
        -Headers @{ Authorization = "Bearer $($c.token)" } -Body $body -TimeoutSec 20
  [pscustomobject]@{ Code = $r.code; Key = $key; Host = "escale-$($r.code)"; ExpireSecondes = $r.expiresInSeconds }
}

function Invoke-EscaleSsh {
  param($Session, [string]$Remote)
  $known = Join-Path $script:ConfDir "known_hosts"
  & ssh.exe -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 `
     -o "UserKnownHostsFile=$known" -o StrictHostKeyChecking=accept-new -l $Session.User $Session.Host $Remote 2>&1
}

function Wait-EscaleSession {
  # Attend que le client ait validé (broker /status), mémorise le compte Windows, puis attend que le SSH réponde.
  param($Session, [int]$TimeoutMin = 10, [int]$PollSec = 4)
  $c = Get-EscaleConfig
  $derniereEtape = ''
  $fin = (Get-Date).AddMinutes($TimeoutMin)
  $user = $null
  while ((Get-Date) -lt $fin) {
    try {
      $st = Invoke-RestMethod -Uri ($c.brokerUrl.TrimEnd('/') + '/status') -Method Post -ContentType 'application/json' `
              -Headers @{ Authorization = "Bearer $($c.token)" } -Body (@{ code = $Session.Code } | ConvertTo-Json -Compress) -TimeoutSec 15
    } catch { $st = $null }
    # `login` = forme exacte du login SSH (nom court pour un compte local, DOMAINE\nom pour un domaine ou AzureAD) ; `user` = même valeur, anciens clients.
    if ($st -and $st.state -eq 'connected') { $l = if ($st.login) { $st.login } else { $st.user }; if ($l) { $user = $l; break } }
    if ($st -and $st.state -eq 'unknown') { throw "Code inconnu ou expiré : en recréer un." }
    # Clients récents (Escale >= 1.4) : étape en cours et dernière erreur ; absents chez les anciens clients.
    if ($st -and $st.erreur) { throw "Le poste du client signale une erreur : $($st.erreur) (étape : $($st.etape)). Voir C:\escale-log.txt chez le client." }
    if ($st -and $st.etape -and $st.etape -ne $derniereEtape) { $derniereEtape = $st.etape; Write-Host "Client : $derniereEtape" }
    Start-Sleep -Seconds $PollSec
  }
  if (-not $user) { throw "Le client n'a pas validé le code à temps (code non validé : le client n'a pas tapé le code ou cliqué « Autoriser »)." }
  $Session | Add-Member -NotePropertyName User -NotePropertyValue $user -Force
  $refus = 0; $dernier = ''
  while ((Get-Date) -lt $fin) {
    $o = Invoke-EscaleSsh $Session 'hostname'
    if ($LASTEXITCODE -eq 0) { return ($o | Where-Object { $_ -notmatch 'quantum|upgraded|openssh.com' }) -join "`n" }
    $dernier = (($o | Where-Object { $_ -notmatch 'quantum|upgraded|openssh.com' }) -join ' ').Trim()
    # Refus d'authentification (et non réseau pas prêt) : inutile d'insister pendant 10 minutes.
    if ($dernier -match 'Permission denied|Connection reset|Connection closed|too many authentication') { $refus++ } else { $refus = 0 }
    if ($refus -ge 3) {
      throw ("Le poste répond mais refuse l'authentification SSH (login essayé : '$user'). Dernier message : $dernier`n" +
             "Pistes : (1) compte Microsoft Entra ID (AzureAD\...) : Windows OpenSSH ne le prend pas officiellement en charge ; " +
             "(2) demander au client le contenu des lignes « SSH REFUS » de C:\escale-log.txt ; " +
             "(3) ne pas insister avec d'autres formes de login : décider avec Alexandre.")
    }
    Start-Sleep -Seconds $PollSec
  }
  throw "Le poste du client ne répond pas en SSH (Tailscale pas encore connecté ?). Dernier message : $dernier"
}

function Invoke-EscaleRemote {
  param($Session, [Parameter(Mandatory)][string]$Script)
  $Script = '$ProgressPreference = ''SilentlyContinue''; ' + $Script   # sinon les barres de progression noient le flux d'erreur (XML tronque)
  $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
  # Limite Windows de la ligne de commande (~8 Ko côté SSH) : au-delà, passer par Invoke-EscaleScript (envoi du fichier).
  if ($b64.Length -gt 6000) { throw "Script trop long pour une ligne de commande ($($b64.Length) octets encodés, limite ~6000) : utilisez Invoke-EscaleScript -Path <fichier.ps1>." }
  $o = Invoke-EscaleSsh $Session "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64"
  ($o | Where-Object { $_ -notmatch 'quantum|upgraded|openssh.com|^#< CLIXML|<Objs ' }) -join "`n"
}

function Remove-EscaleSession {
  param($Session)
  Remove-Item "$($Session.Key)", "$($Session.Key).pub" -Force -ErrorAction SilentlyContinue
}

function Send-EscaleFile {
  # Envoie un fichier sur le poste client par scp (l'enveloppe Escale le journalise comme « transfert »).
  param($Session, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$RemotePath)
  $known = Join-Path $script:ConfDir "known_hosts"
  & scp.exe -O -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes "-oUserKnownHostsFile=$known" $Path "$($Session.User)@$($Session.Host):$RemotePath" 2>&1 |
    Where-Object { $_ -notmatch 'quantum|upgraded|openssh.com' }
  if ($LASTEXITCODE -ne 0) { throw "scp a échoué (code $LASTEXITCODE)." }
}

function Invoke-EscaleScript {
  # Envoie un script .ps1 sur le poste (C:\ProgramData\Escale\tools, supprimé en fin de session) puis l'exécute :
  # pas de limite de longueur de ligne de commande. Le fichier est journalisé comme transfert par Escale (transparence).
  param($Session, [Parameter(Mandatory)][string]$Path, [string[]]$Arguments = @())
  if (-not (Test-Path $Path)) { throw "Fichier introuvable : $Path" }
  $name = ([IO.Path]::GetFileName($Path) -replace '[^A-Za-z0-9._-]', '_')
  $null = Invoke-EscaleRemote $Session -Script 'New-Item -ItemType Directory -Force C:\ProgramData\Escale\tools | Out-Null'
  Send-EscaleFile $Session $Path "C:/ProgramData/Escale/tools/$name"
  $a = ($Arguments | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }) -join ' '
  Invoke-EscaleRemote $Session -Script "& 'C:\ProgramData\Escale\tools\$name' $a"
}

function ConvertFrom-FixitReport {
  # Décode la sortie de Get-FixitReport (une ligne JSON) et vérifie qu'elle est exploitable. Sinon : erreur explicite
  # avec le texte brut renvoyé par le poste (tronqué) et le code de sortie SSH. Ne renvoie jamais un faux « succès ».
  param([string]$Text, $SshExitCode)
  $brut = if ($Text) { $Text.Trim() } else { '' }
  $court = if ($brut.Length -gt 600) { $brut.Substring(0, 600) + ' […]' } else { $brut }
  $ligne = $brut -split "`r?`n" | Where-Object { $_ -match '^\s*\{' } | Select-Object -Last 1
  $o = $null
  if ($ligne) { try { $o = $ligne | ConvertFrom-Json } catch { $o = $null } }
  if (-not $o) { throw "Fixit : sortie du poste illisible (code SSH $SshExitCode). Texte brut : $court" }
  if (-not $o.Mode) { throw "Fixit : réponse inattendue, champ Mode absent (code SSH $SshExitCode). Texte brut : $court" }
  if ($null -eq $o.ExitCode) { throw "Fixit : aucun code de retour (échec ou délai dépassé ; méthode $($o.Method)). LogTail : $(($o.LogTail | Select-Object -Last 5) -join ' | ') Stderr : $($o.Stderr)" }
  if ($null -eq $o.Json) { throw "Fixit : code de retour $($o.ExitCode) ($($o.ExitMeaning)) mais aucune sortie JSON exploitable. Stderr : $($o.Stderr) StdoutIfNotJson : $($o.StdoutIfNotJson)" }
  $o
}

function Invoke-EscaleFixit {
  # Installe Fixit sur le poste client (release officielle GitHub, SHA-256 vérifié, supprimé en fin de session) puis le lance.
  # Modes : Lister | Diagnostic | Problemes | Action (avec -ActionId ; TOUJOURS -Simulation d'abord, action réelle seulement avec accord).
  param($Session, [ValidateSet('Lister','Diagnostic','Problemes','Action')][string]$Mode = 'Diagnostic',
        [string]$ActionId, [switch]$Simulation)
  $remote = 'C:/ProgramData/Escale/tools/Invoke-Fixit.ps1'
  $null = Invoke-EscaleRemote $Session -Script 'New-Item -ItemType Directory -Force C:\ProgramData\Escale\tools | Out-Null'
  Send-EscaleFile $Session (Join-Path $PSScriptRoot 'Invoke-Fixit.ps1') $remote
  $args2 = "-Mode $Mode"
  if ($ActionId) { $args2 += " -ActionId '$($ActionId -replace "[^A-Za-z0-9._-]",'')'" }
  if ($Simulation) { $args2 += ' -Simulation' }
  $txt = Invoke-EscaleRemote $Session -Script ". C:\ProgramData\Escale\tools\Invoke-Fixit.ps1; Install-Fixit | Out-Null; Get-FixitReport $args2"
  $codeSsh = $LASTEXITCODE
  ConvertFrom-FixitReport -Text $txt -SshExitCode $codeSsh
}
