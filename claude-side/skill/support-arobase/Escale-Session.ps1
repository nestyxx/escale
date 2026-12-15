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
$script:SkillFile = $PSCommandPath
# Bruit d'OpenSSH à ne jamais mélanger aux résultats (avertissements post-quantiques, « Permanently added … known hosts »).
$script:BruitSsh = 'quantum|upgraded|openssh\.com|Permanently added|^#< CLIXML|<Objs '
function Remove-SshNoise { process { if ($_ -notmatch $script:BruitSsh) { $_ } } }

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
  # Phrase secrete VIDE : la forme -N '""' donne une phrase secrete litterale sous PowerShell 7 (la cle est alors refusee en BatchMode).
  # Start-Process transmet la ligne telle quelle : meme resultat sous Windows PowerShell 5.1 et PowerShell 7.
  Start-Process -FilePath ssh-keygen.exe -ArgumentList ('-q -t ed25519 -N "" -C escale-{0} -f "{1}"' -f $id, $key) -Wait -NoNewWindow
  $chk = Start-Process -FilePath ssh-keygen.exe -ArgumentList ('-y -P "" -f "{0}"' -f $key) -Wait -NoNewWindow -PassThru -RedirectStandardOutput "$key.chk"
  Remove-Item "$key.chk" -Force -EA SilentlyContinue
  if ($chk.ExitCode -ne 0) { throw "Cle jetable protegee par une phrase secrete (inattendu) : $key" }
  $pub = (Get-Content "$key.pub" -Raw).Trim()
  $body = @{ sshPublicKey = $pub; maxMinutes = $MaxMinutes } | ConvertTo-Json -Compress
  $r = Invoke-RestMethod -Uri ($c.brokerUrl.TrimEnd('/') + '/create') -Method Post -ContentType 'application/json' `
        -Headers @{ Authorization = "Bearer $($c.token)" } -Body $body -TimeoutSec 20
  [pscustomobject]@{ Code = $r.code; Key = $key; Host = "escale-$($r.code)"; ExpireSecondes = $r.expiresInSeconds }
}

function Invoke-EscaleSsh {
  param($Session, [string]$Remote)
  $known = Join-Path $script:ConfDir "known_hosts"
  & ssh.exe -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR `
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
    if (-not (Test-Path $Session.Key)) { throw "Session annulée (clé jetable supprimée) : attente interrompue." }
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
    if (-not (Test-Path $Session.Key)) { throw "Session annulée (clé jetable supprimée) : attente interrompue." }
    $o = Invoke-EscaleSsh $Session 'hostname'
    if ($LASTEXITCODE -eq 0) { return ($o | Remove-SshNoise) -join "`n" }
    $dernier = (($o | Remove-SshNoise) -join ' ').Trim()
    # Refus d'authentification (et non réseau pas prêt) : inutile d'insister pendant 10 minutes.
    if ($dernier -match 'Permission denied|Connection reset|Connection closed|too many authentication') { $refus++ } else { $refus = 0 }
    if ($refus -ge 3) {
      # Une seule sonde détaillée : le serveur accepte-t-il la clé, et le client la signe-t-il ? (-vv)
      $known = Join-Path $script:ConfDir "known_hosts"
      $v = (& ssh.exe -vv -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 "-oUserKnownHostsFile=$known" -o StrictHostKeyChecking=accept-new -l $Session.User $Session.Host hostname 2>&1 | Out-String)
      $accepte = $v -match 'Server accepts key'; $nonSigne = $v -match 'did not send a packet'
      if ($accepte -and $nonSigne) {
        throw ("Le serveur accepte la clé mais ce poste ne la signe pas : la clé jetable locale est inutilisable (phrase secrète involontaire, droits du fichier). " +
               "Ce n'est PAS un problème de compte Windows du client. Créer une nouvelle session (New-EscaleSession) avec un code neuf. Clé : $($Session.Key)")
      }
      if (-not $accepte) {
        throw ("Le poste répond mais le serveur n'accepte pas la clé (login essayé : '$user'). Dernier message : $dernier" + "`n" +
               "Pistes : (1) compte Microsoft Entra ID (AzureAD\...) : Windows OpenSSH ne le prend pas officiellement en charge ; " +
               "(2) demander au client le contenu des lignes « SSH REFUS » de C:\escale-log.txt ; " +
               "(3) code déjà utilisé avec une autre clé : en recréer un ; ne pas insister avec d'autres formes de login : décider avec Alexandre.")
      }
      throw "Le poste répond mais l'authentification SSH échoue (login essayé : '$user'). Dernier message : $dernier. Relancer avec ssh -vv pour le détail."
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
  ($o | Remove-SshNoise) -join "`n"
}

function Remove-EscaleSession {
  param($Session)
  Remove-Item "$($Session.Key)", "$($Session.Key).pub" -Force -ErrorAction SilentlyContinue
  # L'entrée « escale-<code> » de la session ne doit pas s'accumuler dans known_hosts.
  $known = Join-Path $script:ConfDir "known_hosts"
  if ($Session.Host -and (Test-Path $known)) {
    & ssh-keygen.exe -R $Session.Host -f $known 2>&1 | Out-Null
    Remove-Item "$known.old" -Force -ErrorAction SilentlyContinue
  }
}

function Receive-EscaleFile {
  # Télécharge un fichier du poste client vers le poste technicien (scp). Seuls les journaux d'Escale et de Fixit sont
  # autorisés par l'enveloppe Escale (liste blanche) ; le téléchargement est journalisé chez le client.
  param($Session, [Parameter(Mandatory)][string]$RemotePath, [Parameter(Mandatory)][string]$Destination)
  $known = Join-Path $script:ConfDir "known_hosts"
  $o = & scp.exe -O -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes -o LogLevel=ERROR "-oUserKnownHostsFile=$known" "$($Session.User)@$($Session.Host):$RemotePath" $Destination 2>&1 | Remove-SshNoise
  if ($LASTEXITCODE -ne 0) { throw "Téléchargement de '$RemotePath' impossible (code $LASTEXITCODE) : $($o -join ' ')" }
}

function Get-EscaleLogs {
  # Récupère les journaux complets du poste AVANT la fin de session (le client doit encore avoir la fenêtre ouverte) :
  # Escale (C:\escale-log.txt) et Fixit (C:\fixit-log.txt). Renvoie { Escale; Fixit; Manquants; Dossier }.
  param($Session, [string]$Dossier)
  if (-not $Dossier) { $Dossier = Join-Path $script:ConfDir ("journaux-" + $Session.Code) }
  New-Item -ItemType Directory -Force $Dossier | Out-Null
  $manque = @(); $res = @{}
  foreach ($j in @(@('Escale', 'C:/escale-log.txt'), @('Fixit', 'C:/fixit-log.txt'))) {
    $dest = Join-Path $Dossier ($j[0].ToLower() + '-log.txt')
    try { Receive-EscaleFile $Session $j[1] $dest; $res[$j[0]] = [IO.File]::ReadAllText($dest, [Text.Encoding]::UTF8) }
    catch { $manque += "$($j[0]) : $($_.Exception.Message)"; $res[$j[0]] = '' }
  }
  [pscustomobject]@{ Escale = $res['Escale']; Fixit = $res['Fixit']; Manquants = $manque; Dossier = $Dossier }
}

function Send-EscaleFile {
  # Envoie un fichier sur le poste client par scp (l'enveloppe Escale le journalise comme « transfert »).
  param($Session, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$RemotePath)
  $known = Join-Path $script:ConfDir "known_hosts"
  & scp.exe -O -i $Session.Key -o IdentitiesOnly=yes -o BatchMode=yes -o LogLevel=ERROR "-oUserKnownHostsFile=$known" $Path "$($Session.User)@$($Session.Host):$RemotePath" 2>&1 |
    Remove-SshNoise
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
  # Un diagnostic dure de 1 à 3 minutes : un message « en cours depuis X s » s'affiche toutes les 15 s.
  # Contrôle toujours ExitCode et ExitMeaning du résultat (2 = option invalide, p. ex. un ActionId inexistant).
  param($Session, [ValidateSet('Lister','Diagnostic','Problemes','Action')][string]$Mode = 'Diagnostic',
        [string]$ActionId, [switch]$Simulation, [int]$TimeoutSec = 600)
  $remote = 'C:/ProgramData/Escale/tools/Invoke-Fixit.ps1'
  $null = Invoke-EscaleRemote $Session -Script 'New-Item -ItemType Directory -Force C:\ProgramData\Escale\tools | Out-Null'
  Send-EscaleFile $Session (Join-Path $PSScriptRoot 'Invoke-Fixit.ps1') $remote
  $args2 = "-Mode $Mode -TimeoutSec $TimeoutSec"
  if ($ActionId) { $args2 += " -ActionId '$($ActionId -replace "[^A-Za-z0-9._-]",'')'" }
  if ($Simulation) { $args2 += ' -Simulation' }
  $script = ". C:\ProgramData\Escale\tools\Invoke-Fixit.ps1; Install-Fixit | Out-Null; Get-FixitReport $args2"
  # Exécution en tâche de fond pour pouvoir afficher la progression ; arrêt au-delà du délai + marge.
  $job = Start-Job -ScriptBlock { param($f, $sess, $sc) . $f; Invoke-EscaleRemote $sess -Script $sc } -ArgumentList $script:SkillFile, $Session, $script
  $t0 = Get-Date
  try {
    while (-not (Wait-Job $job -Timeout 15)) {
      $dur = [int]((Get-Date) - $t0).TotalSeconds
      if ($dur -gt ($TimeoutSec + 90)) { Stop-Job $job; throw "Fixit : aucune réponse après $dur s (délai $TimeoutSec s dépassé)." }
      Write-Host "Fixit ($Mode) en cours depuis $dur s…"
    }
    $txt = (Receive-Job $job) -join "`n"
  } finally { Remove-Job $job -Force -ErrorAction SilentlyContinue }
  $rapport = ConvertFrom-FixitReport -Text $txt -SshExitCode 0
  Write-Host ("Fixit : code de retour {0} : {1} ({2} s)" -f $rapport.ExitCode, $rapport.ExitMeaning, $rapport.Seconds)
  $rapport
}

# Rapport PDF de fin d'intervention (HTML + CSS d'impression, converti par Edge) et contrôle du skill.
$rapport = Join-Path $PSScriptRoot 'Escale-Rapport.ps1'
if (Test-Path $rapport) { . $rapport }
