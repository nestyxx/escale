<#
.SYNOPSIS
    Escale : accès SSH éphémère via Tailscale pour un diagnostic à distance (version A).

.DESCRIPTION
    Le client lance ce script, donne son accord, et un technicien Arobase peut se connecter en SSH
    (clé publique uniquement) via Tailscale, sans aucun port ouvert côté client.
    À la fin (bouton, expiration, fermeture, plantage, redémarrage) TOUT est nettoyé.

    Compatible Windows PowerShell 5.1, Windows 11. Aucun secret en dur : la clé Tailscale à usage
    unique est saisie par le client (ou -AuthKey), la clé PUBLIQUE SSH vient de -PublicKeyFile
    ou du fichier de config.

.PARAMETER AuthKey        Clé d'auth Tailscale (tskey-auth-...). Sinon saisie dans la fenêtre.
.PARAMETER PublicKeyFile  Fichier .pub de la clé SSH publique Arobase.
.PARAMETER MaxMinutes     Durée maximale de la session (défaut 120).
.PARAMETER NoGui          Mode console (consentement tapé au clavier).
.PARAMETER DryRun         Affiche tout ce qui serait fait, ne modifie RIEN.
.PARAMETER Cleanup        Force le nettoyage complet (utilisé aussi par la tâche de secours).
.PARAMETER AllowUser      Compte autorisé à se connecter en SSH (défaut : compte qui lance le script).
.PARAMETER Provider       Manual (version A) ou Broker (version B, non implémenté).
.PARAMETER ConfigFile     JSON optionnel : { "PublicKeyFile": "...", "PublicKey": "ssh-ed25519 ...", "MaxMinutes": 120, "AllowUser": "..." }
                          Par défaut : escale.config.json à côté du script.
.PARAMETER Force          Autorise à continuer si Tailscale est déjà connecté à un autre tailnet (déconseillé).
.PARAMETER Elevated       Interne : indique que le script a été relancé avec élévation.
#>
[CmdletBinding()]
param(
    [string]$AuthKey,
    [string]$PublicKeyFile,
    [ValidateRange(5, 480)][int]$MaxMinutes = 0,
    [switch]$NoGui,
    [switch]$DryRun,
    [switch]$Cleanup,
    [string]$AllowUser,
    [ValidateSet('Manual', 'Broker')][string]$Provider = 'Manual',
    [string]$ConfigFile,
    [switch]$Force,
    [switch]$Elevated
)

Set-StrictMode -Version 1.0
$ErrorActionPreference = 'Stop'
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

# ----------------------------------------------------------------------------------------------
# Constantes (aucun secret ici)
# ----------------------------------------------------------------------------------------------
$Script:WorkDir      = Join-Path $env:ProgramData 'Escale'
$Script:LogFile      = Join-Path $Script:WorkDir 'session.log'
$Script:StateFile    = Join-Path $Script:WorkDir 'state.json'
$Script:TempDir      = Join-Path $Script:WorkDir 'tmp'
$Script:ToolsDir     = Join-Path $Script:WorkDir 'tools'
$Script:SelfCopyDir  = Join-Path $Script:WorkDir 'bin'
$Script:TaskName     = 'Escale-Cleanup'
$Script:FwRuleName   = 'Escale SSH (Tailscale uniquement)'
$Script:KeyTag       = 'escale-session'
$Script:BlockBegin   = '# BEGIN Escale (ne pas modifier : retire automatiquement)'
$Script:BlockEnd     = '# END Escale'
$Script:SshDir       = Join-Path $env:ProgramData 'ssh'
$Script:SshdConfig   = Join-Path $Script:SshDir 'sshd_config'
$Script:AdminKeys    = Join-Path $Script:SshDir 'administrators_authorized_keys'
$Script:TsExe        = Join-Path ${env:ProgramFiles} 'Tailscale\tailscale.exe'
$Script:SshdExe      = Join-Path $env:SystemRoot 'System32\OpenSSH\sshd.exe'
$Script:TsMsiUrl     = 'https://pkgs.tailscale.com/stable/tailscale-setup-latest-{0}.msi'
$Script:DefaultMax   = 120
# Clé PUBLIQUE SSH intégrée à l'exe par build.ps1 (publique : pas un secret). Vide dans le dépôt.
$Script:EmbeddedPublicKey = ''
$Script:MutexName    = 'Global\EscaleLock'
# SID pour être indépendant de la langue de Windows (Administrateurs / Administrators)
$Script:SidSystem = '*S-1-5-18'
$Script:SidAdmins = '*S-1-5-32-544'

# Chemin du script / de l'exe courant (ps2exe : $PSCommandPath est vide)
$Script:ProcPath = (Get-Process -Id $PID).Path
$Script:IsExe    = ($Script:ProcPath -notmatch '(?i)powershell|pwsh')
$Script:SelfPath = if ($Script:IsExe) { $Script:ProcPath } elseif ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
$Script:SelfDir  = Split-Path -Parent $Script:SelfPath

# ----------------------------------------------------------------------------------------------
# Journal : horodaté, JAMAIS de secret (filtre systématique)
# ----------------------------------------------------------------------------------------------
function Hide-Secrets {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    $t = $Text -replace 'tskey-[A-Za-z0-9\-_]+', 'tskey-***'
    $t = $t -replace '(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----', '[CLE PRIVEE MASQUEE]'
    return $t
}

function Write-Log {
    param([string]$Message, [ValidateSet('INFO', 'WARN', 'ERREUR', 'DRYRUN')][string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, (Hide-Secrets $Message)
    if ($DryRun) { Write-Host $line; return }   # DryRun : jamais d'écriture sur disque
    try {
        if (-not (Test-Path $Script:WorkDir)) { Initialize-WorkDir }
        Add-Content -Path $Script:LogFile -Value $line -Encoding UTF8
    } catch { }
    if ($NoGui) { Write-Host $line } else { Write-Verbose $line }
}

# Exécute (ou simule) une action. En DryRun : décrit, ne fait rien.
function Invoke-Step {
    param([string]$Description, [scriptblock]$Action)
    if ($DryRun) { Write-Log "[SIMULATION] $Description" 'DRYRUN'; return }
    Write-Log $Description
    & $Action
}

# ----------------------------------------------------------------------------------------------
# Utilitaires
# ----------------------------------------------------------------------------------------------
function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# Dossier de travail : accessible SYSTEM + Administrateurs uniquement.
# (Indispensable : la tâche de secours s'exécute en SYSTEM, un dossier modifiable par les
#  utilisateurs standards permettrait une élévation de privilèges.)
function Initialize-WorkDir {
    if (-not (Test-Path $Script:WorkDir)) { New-Item -ItemType Directory -Path $Script:WorkDir -Force | Out-Null }
    & icacls.exe $Script:WorkDir /inheritance:r /grant:r "${Script:SidSystem}:(OI)(CI)F" "${Script:SidAdmins}:(OI)(CI)F" | Out-Null
}

function Save-State { param($State) ($State | ConvertTo-Json -Depth 6) | Set-Content -Path $Script:StateFile -Encoding UTF8 }
function Get-State {
    if (Test-Path $Script:StateFile) {
        try { return (Get-Content $Script:StateFile -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { Write-Log "state.json illisible : $($_.Exception.Message)" 'WARN' }
    }
    return $null
}
function New-State {
    return [pscustomobject]@{
        Version = 1; StartedUtc = (Get-Date).ToUniversalTime().ToString('o'); ExpiresUtc = $null
        InstalledTailscale = $false; InstalledOpenSSH = $false
        SshdPrevStartType = $null; SshdPrevRunning = $false
        DefaultFwRuleWasEnabled = $false; AuthorizedKeysExisted = $false; SshdConfigExisted = $false
        TsHostname = $null; TsDnsName = $null; TsIp = $null; AllowUser = $null; Active = $false
    }
}
function Set-StateProp { param($State, [string]$Name, $Value) $State.$Name = $Value; if (-not $DryRun) { Save-State $State } }

function Get-TsExe {
    if (Test-Path $Script:TsExe) { return $Script:TsExe }
    $c = Get-Command tailscale.exe -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    return $null
}
function Get-TsStatus {
    $ts = Get-TsExe
    if (-not $ts) { return $null }
    try { $j = & $ts status --json 2>$null | Out-String; if ($j.Trim()) { return ($j | ConvertFrom-Json) } } catch { }
    return $null
}

function New-Suffix { -join ((48..57) + (97..122) | Get-Random -Count 4 | ForEach-Object { [char]$_ }) }
function New-SupportHostname {
    $pc = ($env:COMPUTERNAME.ToLower() -replace '[^a-z0-9-]', '')
    if ($pc.Length -gt 20) { $pc = $pc.Substring(0, 20) }
    return "support-$pc-$(New-Suffix)"
}

# ----------------------------------------------------------------------------------------------
# Fournisseurs d'identifiants de session
# ----------------------------------------------------------------------------------------------
function Get-Config {
    $path = $ConfigFile
    if (-not $path) { $path = Join-Path $Script:SelfDir 'escale.config.json' }
    if (Test-Path $path) {
        try { return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { throw "Fichier de config invalide ($path) : $($_.Exception.Message)" }
    }
    return $null
}
function Get-ConfigValue { param($Cfg, [string]$Name) if ($Cfg -and $Cfg.PSObject.Properties[$Name]) { return $Cfg.$Name } return $null }

function Read-PublicKey {
    param([string]$Path, [string]$Inline)
    $raw = $Inline
    if (-not $raw -and $Path) {
        if (-not (Test-Path $Path)) { throw "Clé publique introuvable : $Path" }
        $raw = (Get-Content $Path -Raw -Encoding UTF8)
    }
    if (-not $raw) { throw "Aucune clé publique SSH fournie (-PublicKeyFile ou fichier de config)." }
    if ($raw -match 'PRIVATE KEY') { throw "Ceci est une clé PRIVÉE. Refusé : fournissez uniquement la clé publique (.pub)." }
    $line = ($raw -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1).Trim()
    if ($line -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com)\s+[A-Za-z0-9+/=]+(\s+.*)?$') {
        throw "Format de clé publique SSH non reconnu."
    }
    $parts = $line -split '\s+', 3
    return ('{0} {1}' -f $parts[0], $parts[1])   # on jette le commentaire, remplacé par notre balise
}

<#
  Get-SessionCredentials : SEUL point d'entrée pour obtenir clé Tailscale + clé publique + durée.
  - Manual (version A) : clé collée par le client / -AuthKey ; clé publique depuis fichier/config.
  - Broker (version B, STUB) : voir Get-SessionCredentialsBroker.
#>
function Get-SessionCredentials {
    param([ValidateSet('Manual', 'Broker')][string]$Provider, [string]$Code)
    switch ($Provider) {
        'Manual' { return Get-SessionCredentialsManual -Code $Code }
        'Broker' { return Get-SessionCredentialsBroker -Code $Code }
    }
}

function Get-SessionCredentialsManual {
    param([string]$Code)
    $cfg = Get-Config
    $key = if ($Code) { $Code } else { $AuthKey }
    $key = if ($key) { $key.Trim() } else { $key }
    if ($key -and $key -notmatch '^tskey-[A-Za-z0-9\-_]{10,}$') { throw "Ce code de session n'a pas le bon format." }
    $pubFile = if ($PublicKeyFile) { $PublicKeyFile } else { Get-ConfigValue $cfg 'PublicKeyFile' }
    $pubInl  = Get-ConfigValue $cfg 'PublicKey'
    if (-not $pubInl -and -not $pubFile -and $Script:EmbeddedPublicKey) { $pubInl = $Script:EmbeddedPublicKey }
    $max = if ($MaxMinutes -gt 0) { $MaxMinutes } elseif (Get-ConfigValue $cfg 'MaxMinutes') { [int](Get-ConfigValue $cfg 'MaxMinutes') } else { $Script:DefaultMax }
    return [pscustomobject]@{
        AuthKey = $key; PublicKey = (Read-PublicKey -Path $pubFile -Inline $pubInl)
        MaxMinutes = [Math]::Min([Math]::Max($max, 5), 480); Source = 'Manual'
    }
}

<#
  VERSION B — STUB (non implémenté volontairement).
  Contrat prévu :
    POST https://<broker-arobase>/support/redeem
      corps JSON : { "code": "<code de session à 6-8 caractères>", "host": "<nom du PC>" }
    réponse 200 JSON :
      { "authKey": "tskey-auth-...",       # clé à usage unique, éphémère, taguée tag:support-client
        "sshPublicKey": "ssh-ed25519 ...", # clé publique du technicien (ou du poste Claude) pour CETTE session
        "maxMinutes": 120 }
    codes d'erreur : 404 code inconnu/expiré, 409 code déjà utilisé, 429 trop d'essais.
  Exigences : HTTPS uniquement, code à usage unique et expirant vite, aucune donnée client envoyée
  hormis le nom du PC, la réponse ne doit jamais être journalisée.
#>
function Get-SessionCredentialsBroker {
    param([string]$Code)
    throw "Fournisseur 'Broker' non implémenté (version B). Utilisez -Provider Manual."
}

# ----------------------------------------------------------------------------------------------
# Installation : Tailscale
# ----------------------------------------------------------------------------------------------
function Install-Tailscale {
    param($State)
    if (Get-TsExe) { Write-Log 'Tailscale déjà installé : conservé tel quel à la fin.'; return }
    $arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } elseif ([Environment]::Is64BitOperatingSystem) { 'amd64' } else { 'x86' }
    $url = $Script:TsMsiUrl -f $arch
    Invoke-Step "Télécharger Tailscale ($url) et vérifier la signature Authenticode" {
        $msi = Join-Path $Script:TempDir 'tailscale-setup.msi'
        $ok = $false
        try {
            Invoke-WebRequest -Uri $url -OutFile $msi -UseBasicParsing
            $sig = Get-AuthenticodeSignature -FilePath $msi
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Tailscale') {
                throw "Signature Authenticode invalide ($($sig.Status))."
            }
            Write-Log "Signature valide : $($sig.SignerCertificate.Subject)"
            Set-StateProp $State 'InstalledTailscale' $true
            $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart TS_NOLAUNCH=true" -Wait -PassThru
            if ($p.ExitCode -notin 0, 3010) { throw "msiexec a renvoyé $($p.ExitCode)." }
            $ok = $true
        } catch {
            Write-Log "Installation MSI échouée : $($_.Exception.Message)" 'WARN'
        } finally { Remove-Item $msi -Force -ErrorAction SilentlyContinue }
        if (-not $ok) {
            $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
            if (-not $wg) { throw 'Impossible d''installer Tailscale (MSI refusé et winget absent).' }
            Write-Log 'Repli : winget install Tailscale.Tailscale'
            Set-StateProp $State 'InstalledTailscale' $true
            & winget.exe install --id Tailscale.Tailscale -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
        }
        if (-not (Get-TsExe)) { throw 'Tailscale introuvable après installation.' }
        Start-Service -Name Tailscale -ErrorAction SilentlyContinue
    }
}

# ----------------------------------------------------------------------------------------------
# Installation : OpenSSH Server
# ----------------------------------------------------------------------------------------------
function Install-OpenSsh {
    param($State)
    $svc = Get-Service -Name sshd -ErrorAction SilentlyContinue
    if ($svc) {
        Write-Log 'OpenSSH Server déjà présent : conservé tel quel à la fin (état d''origine restauré).'
        Set-StateProp $State 'SshdPrevStartType' ([string]$svc.StartType)
        Set-StateProp $State 'SshdPrevRunning' ($svc.Status -eq 'Running')
        return
    }
    Invoke-Step 'Installer la fonctionnalité Windows OpenSSH.Server (Add-WindowsCapability)' {
        Set-StateProp $State 'InstalledOpenSSH' $true
        $r = Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
        Write-Log "OpenSSH.Server : RestartNeeded=$($r.RestartNeeded)"
        if (-not (Get-Service -Name sshd -ErrorAction SilentlyContinue)) { throw 'Service sshd introuvable après installation.' }
        Set-StateProp $State 'SshdPrevStartType' 'Disabled'
        Set-StateProp $State 'SshdPrevRunning' $false
    }
}

# ----------------------------------------------------------------------------------------------
# sshd_config durci (bloc balisé en TÊTE de fichier : en sshd, la 1re valeur l'emporte)
# ----------------------------------------------------------------------------------------------
function Remove-SshdBlock {
    if (-not (Test-Path $Script:SshdConfig)) { return }
    $lines = Get-Content $Script:SshdConfig -Encoding UTF8
    $out = New-Object System.Collections.Generic.List[string]; $skip = $false
    foreach ($l in $lines) {
        if ($l -eq $Script:BlockBegin) { $skip = $true; continue }
        if ($l -eq $Script:BlockEnd) { $skip = $false; continue }
        if (-not $skip) { $out.Add($l) }
    }
    Set-Content -Path $Script:SshdConfig -Value $out -Encoding ASCII
}

function Set-SshdBlock {
    param([string]$User, [string]$ListenIp)
    $block = @(
        $Script:BlockBegin,
        'PubkeyAuthentication yes',
        'PasswordAuthentication no',
        'KbdInteractiveAuthentication no',
        'PermitEmptyPasswords no',
        'AuthenticationMethods publickey',
        "AllowUsers $User",
        'LogLevel INFO',
        'MaxAuthTries 3',
        'LoginGraceTime 30',
        'ClientAliveInterval 60',
        'ClientAliveCountMax 3'
    )
    if ($ListenIp) { $block += "ListenAddress $ListenIp" }
    $block += $Script:BlockEnd
    Remove-SshdBlock
    $existing = if (Test-Path $Script:SshdConfig) { @(Get-Content $Script:SshdConfig -Encoding UTF8) } else { @() }
    Set-Content -Path $Script:SshdConfig -Value ($block + $existing) -Encoding ASCII
}

function Set-AdminKeyAcl {
    # SYSTEM + Administrateurs uniquement (sinon sshd ignore le fichier)
    & icacls.exe $Script:AdminKeys /inheritance:r /grant:r "${Script:SidSystem}:F" "${Script:SidAdmins}:F" | Out-Null
}

function Add-AuthorizedKey {
    param([string]$PublicKey)
    Remove-AuthorizedKey
    $line = "$PublicKey $Script:KeyTag"
    Add-Content -Path $Script:AdminKeys -Value $line -Encoding ASCII
    Set-AdminKeyAcl
}
function Remove-AuthorizedKey {
    if (-not (Test-Path $Script:AdminKeys)) { return }
    $keep = @(Get-Content $Script:AdminKeys -Encoding ASCII | Where-Object { $_ -and ($_ -notmatch [regex]::Escape($Script:KeyTag)) })
    if ($keep.Count -eq 0) { Remove-Item $Script:AdminKeys -Force } else { Set-Content -Path $Script:AdminKeys -Value $keep -Encoding ASCII; Set-AdminKeyAcl }
}

# ----------------------------------------------------------------------------------------------
# Pare-feu
# ----------------------------------------------------------------------------------------------
function Set-FirewallRules {
    param($State)
    # La capacité OpenSSH crée une règle « OpenSSH-Server-In-TCP » ouverte à tous : on la coupe pendant la session.
    $def = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
    if ($def) {
        Set-StateProp $State 'DefaultFwRuleWasEnabled' ($def.Enabled -eq 'True')
        if ($def.Enabled -eq 'True') { Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }
    }
    Get-NetFirewallRule -DisplayName $Script:FwRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName $Script:FwRuleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 `
        -RemoteAddress '100.64.0.0/10' -Profile Any -Description 'Temporaire - support Arobase' | Out-Null
}
function Remove-FirewallRules {
    param($State)
    Get-NetFirewallRule -DisplayName $Script:FwRuleName -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    if ($State -and $State.DefaultFwRuleWasEnabled) {
        Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
    }
}

# ----------------------------------------------------------------------------------------------
# Tailscale : connexion
# ----------------------------------------------------------------------------------------------
function Connect-Tailscale {
    param($State, [string]$Key, [string]$HostName)
    $ts = Get-TsExe
    $keyFile = $null
    $verTxt = (& $ts version 2>$null | Select-Object -First 1)
    $ver = $null; try { $ver = [version]($verTxt -replace '[^\d\.].*$', '') } catch { }
    $tsArgs = @('up', "--hostname=$HostName", '--accept-dns=false', '--accept-routes=false', '--reset')
    try {
        if ($ver -and $ver -ge [version]'1.80') {
            # Clé passée par fichier : n'apparaît pas dans la liste des processus
            $keyFile = Join-Path $Script:TempDir 'k.tmp'
            Set-Content -Path $keyFile -Value $Key -Encoding ASCII -NoNewline
            $tsArgs += "--auth-key=file:$keyFile"
        } else {
            Write-Log 'Tailscale < 1.80 : clé passée en argument (visible brièvement dans les processus).' 'WARN'
            $tsArgs += "--auth-key=$Key"
        }
        $out = & $ts @tsArgs 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "tailscale up a échoué : $(Hide-Secrets $out)" }
    } finally {
        if ($keyFile) { Remove-Item $keyFile -Force -ErrorAction SilentlyContinue }
    }
    # Attend l'état Running et l'adresse IP
    $deadline = (Get-Date).AddSeconds(60)
    do {
        Start-Sleep -Seconds 2
        $st = Get-TsStatus
        if ($st -and $st.BackendState -eq 'Running' -and $st.Self -and $st.Self.TailscaleIPs) { break }
    } while ((Get-Date) -lt $deadline)
    if (-not $st -or $st.BackendState -ne 'Running') { throw 'Tailscale ne s''est pas connecté (clé expirée, déjà utilisée ou réseau bloqué ?).' }
    $ip4 = ($st.Self.TailscaleIPs | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1)
    $dns = ([string]$st.Self.DNSName).TrimEnd('.')
    Set-StateProp $State 'TsHostname' $HostName
    Set-StateProp $State 'TsDnsName' $dns
    Set-StateProp $State 'TsIp' $ip4
    Write-Log "Tailscale connecté : $dns ($ip4)"
}

# ----------------------------------------------------------------------------------------------
# Tâche planifiée de secours (SYSTEM) : même nettoyage, même si le script est tué / PC redémarré
# ----------------------------------------------------------------------------------------------
function Register-SafetyTask {
    param([datetime]$ExpiresLocal)
    if (-not (Test-Path $Script:SelfCopyDir)) { New-Item -ItemType Directory -Path $Script:SelfCopyDir -Force | Out-Null }
    $copy = Join-Path $Script:SelfCopyDir (Split-Path -Leaf $Script:SelfPath)
    Copy-Item -Path $Script:SelfPath -Destination $copy -Force
    if ($Script:IsExe) { $exe = $copy; $arg = '-Cleanup' }
    else { $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'; $arg = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$copy`" -Cleanup" }
    $action = New-ScheduledTaskAction -Execute $exe -Argument $arg
    $trigs = @(
        (New-ScheduledTaskTrigger -Once -At $ExpiresLocal),
        (New-ScheduledTaskTrigger -AtStartup)      # un redémarrage met fin à la session
    )
    $prin = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    Register-ScheduledTask -TaskName $Script:TaskName -Action $action -Trigger $trigs -Principal $prin -Settings $set -Force | Out-Null
}

# ----------------------------------------------------------------------------------------------
# DÉMARRAGE de session (avec rollback partiel en cas d'erreur)
# ----------------------------------------------------------------------------------------------
function Start-SupportSession {
    param($Cred, [scriptblock]$Progress)
    $say = { param($m) if ($Progress) { & $Progress $m }; }

    # --- Pré-contrôles -------------------------------------------------------------------------
    $os = [Environment]::OSVersion.Version
    if ($os.Major -lt 10 -or $os.Build -lt 22000) { Write-Log "Windows 11 recommandé (build $($os.Build))." 'WARN' }
    $existing = Get-State
    if ($existing -and $existing.Active) { throw 'Une session est déjà active. Utilisez -Cleanup pour la terminer.' }
    $user = if ($AllowUser) { $AllowUser } else { [Security.Principal.WindowsIdentity]::GetCurrent().Name }
    if ($user -match '^(?i)' + [regex]::Escape($env:COMPUTERNAME) + '\\') { $user = $user.Split('\')[1] }  # compte local : nom seul
    $hostName = New-SupportHostname
    $expires = (Get-Date).AddMinutes($Cred.MaxMinutes)

    $st = Get-TsStatus
    if ($st -and $st.BackendState -in 'Running', 'Starting' -and -not $Force) {
        throw 'Tailscale est déjà connecté à un autre réseau sur ce poste. Arrêt pour ne pas le perturber. Contactez le technicien.'
    }
    if (-not $Cred.AuthKey -and -not $DryRun) { throw 'Aucun code de session fourni.' }

    Write-Log "Début de session : durée max $($Cred.MaxMinutes) min, compte SSH autorisé '$user', hôte '$hostName'."
    if ($DryRun) {
        Write-Log "[SIMULATION] Créer $Script:WorkDir (ACL SYSTEM + Administrateurs) ; état dans state.json" 'DRYRUN'
    } else {
        Initialize-WorkDir
        New-Item -ItemType Directory -Path $Script:TempDir -Force | Out-Null
    }
    $state = New-State
    $state.AllowUser = $user
    $state.ExpiresUtc = $expires.ToUniversalTime().ToString('o')
    if (-not $DryRun) { Save-State $state }

    try {
        & $say 'Mise en place de la protection de fin de session…'
        Invoke-Step "Créer la tâche planifiée de secours '$Script:TaskName' (SYSTEM, expiration $expires + au démarrage)" { Register-SafetyTask -ExpiresLocal $expires }

        & $say 'Préparation de Tailscale (cela peut prendre une minute)…'
        Install-Tailscale -State $state

        & $say 'Préparation du service de connexion sécurisée…'
        Install-OpenSsh -State $state

        & $say 'Configuration de la sécurité…'
        Invoke-Step "Durcir sshd_config (clé publique seule, AllowUsers $user, journaux INFO)" {
            if (-not (Test-Path $Script:SshDir)) { New-Item -ItemType Directory -Path $Script:SshDir -Force | Out-Null }
            if (-not (Test-Path $Script:SshdConfig)) {
                $def = Join-Path $env:SystemRoot 'System32\OpenSSH\sshd_config_default'
                if (Test-Path $def) { Copy-Item $def $Script:SshdConfig } else { New-Item -ItemType File -Path $Script:SshdConfig | Out-Null }
                Set-StateProp $state 'SshdConfigExisted' $false
            } else { Set-StateProp $state 'SshdConfigExisted' $true }
            Set-SshdBlock -User $user -ListenIp $null
        }
        Invoke-Step "Poser la clé publique Arobase dans $Script:AdminKeys (ACL SYSTEM + Administrateurs)" {
            Set-StateProp $state 'AuthorizedKeysExisted' (Test-Path $Script:AdminKeys)
            if (-not (Test-Path $Script:SshDir)) { New-Item -ItemType Directory -Path $Script:SshDir -Force | Out-Null }
            Add-AuthorizedKey -PublicKey $Cred.PublicKey
        }
        Invoke-Step "Pare-feu : port 22 autorisé UNIQUEMENT depuis 100.64.0.0/10 (règle ouverte d'origine désactivée)" { Set-FirewallRules -State $state }

        & $say 'Connexion au réseau sécurisé Arobase…'
        Invoke-Step "tailscale up --hostname=$hostName --accept-dns=false --accept-routes=false (clé masquée)" {
            Connect-Tailscale -State $state -Key $Cred.AuthKey -HostName $hostName
        }

        Invoke-Step 'Restreindre sshd à l''adresse Tailscale, valider la config (sshd -t), démarrer sshd' {
            Set-SshdBlock -User $user -ListenIp $state.TsIp
            $t = & $Script:SshdExe -t 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) { throw "sshd_config invalide : $t" }
            Set-Service -Name sshd -StartupType Manual
            Start-Service -Name sshd
            if ((Get-Service sshd).Status -ne 'Running') { throw 'sshd ne démarre pas.' }
        }
        if ($DryRun) { Write-Log '[SIMULATION] Afficher « Session active » + nom Tailscale + compte à rebours' 'DRYRUN'; return $state }
        Set-StateProp $state 'Active' $true
        Write-Log "Session ACTIVE : $($state.TsDnsName) ($($state.TsIp)), expire à $expires."
        return $state
    } catch {
        Write-Log "Échec au démarrage : $($_.Exception.Message) — retour arrière." 'ERREUR'
        if (-not $DryRun) { Invoke-SupportCleanup }
        throw
    }
}

# ----------------------------------------------------------------------------------------------
# NETTOYAGE (idempotent, chaque étape isolée : une erreur n'empêche pas les suivantes)
# ----------------------------------------------------------------------------------------------
function Invoke-SupportCleanup {
    $mutex = New-Object System.Threading.Mutex($false, $Script:MutexName)
    $locked = $false
    try {
        try { $locked = $mutex.WaitOne(60000) } catch [System.Threading.AbandonedMutexException] { $locked = $true }
        Write-Log 'Nettoyage : début.'
        $state = Get-State
        $try = {
            param([string]$Label, [scriptblock]$Do)
            if ($DryRun) { Write-Log "[SIMULATION] $Label" 'DRYRUN'; return }
            try { & $Do; Write-Log "Nettoyage OK : $Label" } catch { Write-Log "Nettoyage ÉCHEC ($Label) : $($_.Exception.Message)" 'ERREUR' }
        }

        & $try 'arrêt de sshd' { $s = Get-Service sshd -ErrorAction SilentlyContinue; if ($s -and $s.Status -ne 'Stopped') { Stop-Service sshd -Force } }
        & $try 'retrait du bloc sshd_config' { Remove-SshdBlock }
        & $try 'retrait de la clé publique' { Remove-AuthorizedKey }
        & $try 'suppression de la règle de pare-feu' { Remove-FirewallRules -State $state }
        & $try 'état d''origine de sshd (démarrage/exécution)' {
            $s = Get-Service sshd -ErrorAction SilentlyContinue
            if ($s -and $state) {
                $prev = if ($state.SshdPrevStartType) { $state.SshdPrevStartType } else { 'Disabled' }
                Set-Service sshd -StartupType $prev
                if ($state.SshdPrevRunning) { Start-Service sshd }
            } elseif ($s) { Set-Service sshd -StartupType Disabled }
        }
        & $try 'tailscale logout (suppression du nœud éphémère)' {
            $ts = Get-TsExe
            if ($ts) {
                $st = Get-TsStatus
                $ours = $st -and $st.Self -and ([string]$st.Self.HostName -like 'support-*')
                if ($ours -or ($state -and $state.TsHostname)) { & $ts logout 2>&1 | Out-Null }
            }
        }
        if ($state -and $state.InstalledTailscale) {
            & $try 'désinstallation de Tailscale (installé par ce script)' {
                $e = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -eq 'Tailscale' } | Select-Object -First 1
                if ($e -and $e.PSChildName -match '^\{') { Start-Process msiexec.exe -ArgumentList "/x $($e.PSChildName) /qn /norestart" -Wait }
                elseif ($e -and $e.UninstallString) { Start-Process cmd.exe -ArgumentList "/c $($e.UninstallString) /quiet" -Wait }
            }
        }
        if ($state -and $state.InstalledOpenSSH) {
            & $try 'désinstallation d''OpenSSH Server (installé par ce script)' {
                Remove-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
                if (Test-Path $Script:SshDir) { Remove-Item $Script:SshDir -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
        & $try 'suppression des fichiers temporaires (tmp, tools, bin)' {
            foreach ($d in $Script:TempDir, $Script:ToolsDir) { if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue } }
        }
        & $try 'suppression de l''état de session' { if (Test-Path $Script:StateFile) { Remove-Item $Script:StateFile -Force } }
        & $try 'suppression de la tâche planifiée de secours' {
            Unregister-ScheduledTask -TaskName $Script:TaskName -Confirm:$false -ErrorAction SilentlyContinue
        }
        # Le dossier bin (copie du script utilisée par la tâche) est supprimé en dernier, après la tâche.
        & $try 'suppression de la copie du script' { if (Test-Path $Script:SelfCopyDir) { Remove-Item $Script:SelfCopyDir -Recurse -Force -ErrorAction SilentlyContinue } }
        Write-Log 'Nettoyage : terminé. (Le journal session.log est conservé.)'
    } finally {
        if ($locked) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
    }
}

# ----------------------------------------------------------------------------------------------
# Interface WinForms (français)
# ----------------------------------------------------------------------------------------------
function Show-SupportGui {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $font = New-Object System.Drawing.Font('Segoe UI', 10)
    $script:guiState = $null
    $script:guiEnd = $null

    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'Escale – Support à distance'; $f.Font = $font; $f.StartPosition = 'CenterScreen'
    $f.ClientSize = New-Object System.Drawing.Size(520, 330); $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false

    $intro = New-Object System.Windows.Forms.Label
    $intro.Location = '20,15'; $intro.Size = '480,70'
    $intro.Text = "Un technicien Arobase va se connecter à votre poste pour un diagnostic.`r`nVous pouvez arrêter à tout moment." +
                  "`r`nRien ne démarre tant que vous n'avez pas cliqué sur « Autoriser »."
    $f.Controls.Add($intro)

    $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = 'Code de session :'; $lbl.Location = '20,100'; $lbl.AutoSize = $true
    $f.Controls.Add($lbl)
    $tb = New-Object System.Windows.Forms.TextBox; $tb.Location = '20,125'; $tb.Size = '480,27'; $tb.UseSystemPasswordChar = $true
    if ($AuthKey) { $tb.Text = $AuthKey }
    $f.Controls.Add($tb)

    $status = New-Object System.Windows.Forms.Label; $status.Location = '20,170'; $status.Size = '480,90'; $status.Text = ''
    $f.Controls.Add($status)

    $btnOk = New-Object System.Windows.Forms.Button; $btnOk.Text = 'Autoriser'; $btnOk.Location = '20,275'; $btnOk.Size = '150,36'
    $btnOk.BackColor = [System.Drawing.Color]::FromArgb(0, 120, 212); $btnOk.ForeColor = 'White'; $btnOk.FlatStyle = 'Flat'
    $f.Controls.Add($btnOk)
    $btnStop = New-Object System.Windows.Forms.Button; $btnStop.Text = 'Terminer maintenant'; $btnStop.Location = '20,275'; $btnStop.Size = '200,36'
    $btnStop.Visible = $false; $f.Controls.Add($btnStop)
    $btnCancel = New-Object System.Windows.Forms.Button; $btnCancel.Text = 'Annuler'; $btnCancel.Location = '350,275'; $btnCancel.Size = '150,36'
    $f.Controls.Add($btnCancel)

    $timer = New-Object System.Windows.Forms.Timer; $timer.Interval = 1000

    $finish = {
        param([string]$msg)
        $timer.Stop()
        $btnStop.Enabled = $false; $btnOk.Enabled = $false
        $status.Text = 'Fin de la session et nettoyage de votre poste…'; $f.Refresh()
        [System.Windows.Forms.Application]::DoEvents()
        Invoke-SupportCleanup
        $script:guiState = $null
        [System.Windows.Forms.MessageBox]::Show($msg, 'Escale – Support', 'OK', 'Information') | Out-Null
        $f.Tag = 'done'; $f.Close()
    }

    $btnOk.Add_Click({
        $btnOk.Enabled = $false; $tb.Enabled = $false; $btnCancel.Enabled = $false
        try {
            $cred = Get-SessionCredentials -Provider $Provider -Code $tb.Text
            if (-not $cred.AuthKey) { throw 'Veuillez saisir le code de session donné par le technicien.' }
            $script:guiState = Start-SupportSession -Cred $cred -Progress { param($m) $status.Text = $m; $f.Refresh(); [System.Windows.Forms.Application]::DoEvents() }
            $script:guiEnd = (Get-Date).AddMinutes($cred.MaxMinutes)
            $intro.Text = 'Session active. Le technicien peut se connecter.'
            $lbl.Text = 'Nom de ce poste à donner au technicien :'
            $tb.UseSystemPasswordChar = $false; $tb.ReadOnly = $true; $tb.Enabled = $true; $tb.Text = $script:guiState.TsDnsName
            $btnOk.Visible = $false; $btnCancel.Visible = $false; $btnStop.Visible = $true
            $timer.Start()
        } catch {
            $msg = $_.Exception.Message
            $status.Text = "Impossible de démarrer : $msg"
            Write-Log "Échec GUI : $msg" 'ERREUR'
            $btnOk.Enabled = $true; $tb.Enabled = $true; $btnCancel.Enabled = $true
        }
    })
    $timer.Add_Tick({
        if (-not (Test-Path $Script:StateFile)) { # la tâche de secours a fini le travail
            $timer.Stop(); [System.Windows.Forms.MessageBox]::Show('La session est terminée.', 'Escale – Support') | Out-Null; $f.Tag = 'done'; $f.Close(); return
        }
        $left = $script:guiEnd - (Get-Date)
        if ($left.TotalSeconds -le 0) { & $finish 'La durée maximale est atteinte. La session est terminée et votre poste est nettoyé.'; return }
        $status.Text = ('Session active – temps restant : {0:00}:{1:00}:{2:00}' -f [int][Math]::Floor($left.TotalHours), $left.Minutes, $left.Seconds) +
                       "`r`nVous pouvez arrêter à tout moment avec « Terminer maintenant »."
    })
    $btnStop.Add_Click({ & $finish 'La session est terminée. Votre poste a été nettoyé. Merci !' })
    $btnCancel.Add_Click({ $f.Tag = 'done'; $f.Close() })
    $f.Add_FormClosing({
        param($s, $e)
        if ($script:guiState -and $f.Tag -ne 'done') {
            $r = [System.Windows.Forms.MessageBox]::Show('Fermer la fenêtre met fin à la session. Continuer ?', 'Escale – Support', 'YesNo', 'Question')
            if ($r -ne 'Yes') { $e.Cancel = $true; return }
            $timer.Stop(); Invoke-SupportCleanup; $script:guiState = $null
        }
    })
    [void]$f.ShowDialog()
    if ($script:guiState) { Invoke-SupportCleanup }   # filet de sécurité
}

# ----------------------------------------------------------------------------------------------
# Mode console (-NoGui)
# ----------------------------------------------------------------------------------------------
function Start-ConsoleMode {
    Write-Host ''
    Write-Host 'Un technicien Arobase va se connecter à votre poste pour un diagnostic.'
    Write-Host 'Vous pouvez arrêter à tout moment (Ctrl+C).'
    $code = $AuthKey
    if (-not $code -and -not $DryRun) {
        $sec = Read-Host 'Code de session' -AsSecureString
        $code = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
    }
    $cred = Get-SessionCredentials -Provider $Provider -Code $code
    if (-not $DryRun) {
        $ok = Read-Host 'Tapez AUTORISER pour donner votre accord'
        if ($ok -ne 'AUTORISER') { Write-Host 'Annulé. Rien n''a été modifié.'; return }
    }
    $state = $null
    try {
        $state = Start-SupportSession -Cred $cred
        if ($DryRun) { return }
        Write-Host "SESSION ACTIVE – nom du poste : $($state.TsDnsName)  (expire dans $($cred.MaxMinutes) min)"
        $end = (Get-Date).AddMinutes($cred.MaxMinutes)
        while ((Get-Date) -lt $end -and (Test-Path $Script:StateFile)) { Start-Sleep -Seconds 5 }
    } finally {
        if (-not $DryRun -and $state) { Invoke-SupportCleanup; Write-Host 'Session terminée, poste nettoyé.' }
    }
}

# ----------------------------------------------------------------------------------------------
# Point d'entrée
# ----------------------------------------------------------------------------------------------
if ($MyInvocation.InvocationName -eq '.' -or $env:ESCALE_NOMAIN -eq '1') { return }   # permet de charger les fonctions (tests Pester)

try {
    # Élévation UAC si nécessaire (pas utile en DryRun : lecture seule)
    if (-not $DryRun -and -not (Test-IsAdmin)) {
        if ($Elevated) { throw 'Droits administrateur refusés.' }
        $fwd = New-Object System.Collections.Generic.List[string]
        if ($Script:IsExe) { $exe = $Script:SelfPath } else { $exe = (Get-Process -Id $PID).Path; $fwd.AddRange([string[]]@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Script:SelfPath`"")) }
        foreach ($kv in $PSBoundParameters.GetEnumerator()) {
            if ($kv.Value -is [switch]) { if ($kv.Value.IsPresent) { $fwd.Add("-$($kv.Key)") } }
            else { $fwd.Add("-$($kv.Key)"); $fwd.Add("`"$($kv.Value)`"") }
        }
        $fwd.Add('-Elevated')
        Start-Process -FilePath $exe -ArgumentList ($fwd -join ' ') -Verb RunAs
        return
    }

    if ($Cleanup) { Write-Log 'Nettoyage demandé (-Cleanup).'; Invoke-SupportCleanup; return }

    if ($NoGui -or $DryRun) { Start-ConsoleMode } else { Show-SupportGui }
} catch {
    Write-Log "Erreur : $($_.Exception.Message)" 'ERREUR'
    if (-not $NoGui -and -not $DryRun -and -not $Cleanup) {
        try { Add-Type -AssemblyName System.Windows.Forms; [System.Windows.Forms.MessageBox]::Show("Une erreur est survenue :`r`n$($_.Exception.Message)`r`n`r`nVotre poste a été remis en l'état. Contactez le technicien.", 'Escale – Support') | Out-Null } catch { }
    } else { Write-Host "ERREUR : $($_.Exception.Message)" -ForegroundColor Red }
    exit 1
}
