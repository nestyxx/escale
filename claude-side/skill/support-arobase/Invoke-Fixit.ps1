<#
.SYNOPSIS
    Fonctions à exécuter SUR LE POSTE CLIENT (via SSH) pour télécharger et lancer Fixit en mode non interactif.

.DESCRIPTION
    Usage depuis le poste technicien (Claude Code) :
        scp -O Invoke-Fixit.ps1 support-xxx:C:/ProgramData/Escale/Invoke-Fixit.ps1   # ou envoi via ssh + here-string
        ssh support-xxx "powershell -NoProfile -ExecutionPolicy Bypass -Command \". C:/ProgramData/Escale/Invoke-Fixit.ps1; Install-Fixit; Invoke-Fixit -Mode Diagnostic\""

    - Install-Fixit : télécharge la dernière release officielle (nestyxx/fixit) DEPUIS LE POSTE, via la session SSH,
      vérifie le SHA-256 publié par GitHub, range Fixit.exe dans C:\ProgramData\Escale\tools (supprimé en fin de session).
    - Invoke-Fixit : lance Fixit.exe avec Start-Process -Wait -PassThru, renvoie un objet
      { ExitCode, ExitMeaning, Mode, Seconds, Json (objet analysé), LogTail, Stdout, Stderr, Method }.

    LIMITE CONNUE (validée en réel : la méthode Direct fonctionne) : en session SSH le processus tourne en « session 0 »
    sans bureau. Fixit est graphique : --silencieux/--diagnostic peuvent marcher (pas de fenêtre) ou échouer.
    Méthode 'Direct' d'abord ; si échec/timeout -> méthode 'Task' (tâche planifiée à la demande, exécutée en SYSTEM puis
    éventuellement dans la session de l'utilisateur connecté avec -AsUser).
#>

$ProgressPreference = 'SilentlyContinue'
$Script:ArobaseWork = Join-Path $env:ProgramData 'Escale'
$Script:FixitDir    = Join-Path $Script:ArobaseWork 'tools'
$Script:FixitExe    = Join-Path $Script:FixitDir 'Fixit.exe'
$Script:FixitLog    = 'C:\fixit-log.txt'
$Script:ExitMeaning = @{
    0 = 'Tout va bien'; 1 = 'Une étape a échoué'; 2 = 'Option invalide'; 3 = 'Point de restauration impossible'
    4 = 'Poste géré (domaine/Entra/Intune) : action refusée sans --forcer'; 5 = 'Droits administrateur manquants'
    6 = 'Version de Windows non prise en charge'
}

function Install-Fixit {
    [CmdletBinding()] param([string]$Repo = 'nestyxx/fixit', [switch]$Force)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if ((Test-Path $Script:FixitExe) -and -not $Force) { return (Get-Item $Script:FixitExe) }
    if (-not (Test-Path $Script:FixitDir)) { New-Item -ItemType Directory -Path $Script:FixitDir -Force | Out-Null }
    $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers @{ 'User-Agent' = 'escale' }
    $asset = $rel.assets | Where-Object name -eq 'Fixit.exe' | Select-Object -First 1
    if (-not $asset) { throw "Fixit.exe absent de la release $($rel.tag_name)." }
    $tmp = "$Script:FixitExe.part"
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tmp -UseBasicParsing
    $actual = (Get-FileHash $tmp -Algorithm SHA256).Hash.ToLower()
    if ($asset.digest -match '^sha256:(?<h>[0-9a-f]{64})$') {
        if ($actual -ne $Matches.h) { Remove-Item $tmp -Force; throw "Hachage SHA-256 différent ! attendu $($Matches.h) obtenu $actual" }
        Write-Output "SHA-256 vérifié ($actual) – release $($rel.tag_name)"
    } else {
        Write-Warning "Aucun hachage publié par GitHub pour cette release : non vérifié ($actual). Comparez-le manuellement."
    }
    Move-Item $tmp $Script:FixitExe -Force
    # Catalogue d'actions lisible par machine (même version) : contrat décrit dans docs/telecommande.md de Fixit
    $cat = $rel.assets | Where-Object name -eq 'catalogue.json' | Select-Object -First 1
    if ($cat) { Invoke-WebRequest -Uri $cat.browser_download_url -OutFile (Join-Path $Script:FixitDir 'catalogue.json') -UseBasicParsing }
    $sig = Get-AuthenticodeSignature $Script:FixitExe
    Write-Output "Signature Authenticode : $($sig.Status) ($($sig.SignerCertificate.Subject))"
    # Pas de marque « Zone.Identifier » avec Invoke-WebRequest -> pas de SmartScreen. Fixit n'est pas signé.
    Get-Item $Script:FixitExe
}

function Get-FixitLogTail { param([int]$Lines = 60, [long]$FromByte = 0)
    if (-not (Test-Path $Script:FixitLog)) { return @() }
    $all = Get-Content $Script:FixitLog -Encoding UTF8 -ErrorAction SilentlyContinue
    if ($FromByte -gt 0) {
        $fs = [IO.File]::Open($Script:FixitLog, 'Open', 'Read', 'ReadWrite')
        try { if ($FromByte -le $fs.Length) { $fs.Seek($FromByte, 'Begin') | Out-Null; $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8); $all = ($sr.ReadToEnd() -split "`r?`n") } } finally { $fs.Dispose() }
    }
    # [string] explicite : sinon chaque ligne porte PSPath/ReadCount... et ConvertTo-Json gonfle la sortie (7 Mo constatés).
    return [string[]]@($all | Select-Object -Last $Lines | ForEach-Object { [string]$_ })
}

function Invoke-Fixit {
    [CmdletBinding()]
    param(
        [ValidateSet('Diagnostic', 'Problemes', 'Lister', 'Action')][string]$Mode = 'Diagnostic',
        [string]$ActionId,                 # ex. rapide.reseau (Mode Action)
        [switch]$Simulation,               # --simulation (OBLIGATOIRE avant toute action réelle)
        [string[]]$ExtraArgs = @(),        # ex. '--param=interface=Ethernet'. JAMAIS --forcer sans accord explicite d'Alexandre
        [int]$TimeoutSec = 600,
        [ValidateSet('Direct', 'Task', 'Auto')][string]$Method = 'Auto',
        [int]$TailLines = 60,
        [switch]$NoJson                    # Fixit < 2.3.0 (pas de --json) : lire LogTail
    )
    if ($ExtraArgs -contains '--forcer') { throw "--forcer interdit sans décision explicite d'Alexandre (poste géré)." }
    if (-not (Test-Path $Script:FixitExe)) { throw "Fixit.exe absent : lancez Install-Fixit d'abord." }
    $a = New-Object System.Collections.Generic.List[string]
    switch ($Mode) {
        'Diagnostic' { $a.Add('--diagnostic') }
        'Problemes'  { $a.Add('--problemes') }
        'Lister'     { $a.Add('--lister') }
        'Action'     { if (-not $ActionId) { throw 'ActionId requis.' }; $a.Add("--action=$ActionId") }
    }
    if ($Simulation) { $a.Add('--simulation') }
    $a.Add('--silencieux')   # pas de fenêtre ni de question
    if (-not $NoJson) { $a.Add('--json') }          # sortie JSON (Fixit >= 2.3.0) : un document par appel
    $a.Add('--origine=support')                      # le journal distingue ce qui est lancé à distance
    foreach ($x in $ExtraArgs) { $a.Add($x) }

    $logStart = if (Test-Path $Script:FixitLog) { (Get-Item $Script:FixitLog).Length } else { 0 }
    $out = Join-Path $Script:ArobaseWork 'tools\fixit-stdout.txt'
    $err = Join-Path $Script:ArobaseWork 'tools\fixit-stderr.txt'
    Remove-Item $out, $err -Force -ErrorAction SilentlyContinue
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $used = 'Direct'; $code = $null

    if ($Method -in 'Direct', 'Auto') {
        try {
            $p = Start-Process -FilePath $Script:FixitExe -ArgumentList ($a -join ' ') -PassThru -WindowStyle Hidden `
                -RedirectStandardOutput $out -RedirectStandardError $err
            $null = $p.Handle   # garde le handle : sans cela ExitCode reste vide avec -PassThru sans -Wait
            if ($p.WaitForExit($TimeoutSec * 1000)) { $p.WaitForExit(); $code = $p.ExitCode }
            else { $p | Stop-Process -Force; Write-Warning "Délai dépassé ($TimeoutSec s) en méthode Direct." }
        } catch { Write-Warning "Méthode Direct impossible : $($_.Exception.Message)" }
    }
    if ($null -eq $code -and $Method -in 'Task', 'Auto') {
        # Repli : tâche planifiée éphémère en SYSTEM (a un contexte « service » propre ; indépendante du bureau)
        $used = 'Task'; $tn = 'Escale-Fixit-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
        $codeFile = Join-Path $Script:ArobaseWork 'tools\fixit-exit.txt'; Remove-Item $codeFile -Force -ErrorAction SilentlyContinue
        $cmd = "`$p = Start-Process -FilePath '$Script:FixitExe' -ArgumentList '$($a -join ' ')' -Wait -PassThru -WindowStyle Hidden; `$p.ExitCode | Set-Content '$codeFile'"
        $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -EncodedCommand $enc"
        $pr = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName $tn -Action $act -Principal $pr -Force | Out-Null
        try {
            Start-ScheduledTask -TaskName $tn
            $deadline = (Get-Date).AddSeconds($TimeoutSec)
            while ((Get-Date) -lt $deadline -and -not (Test-Path $codeFile)) { Start-Sleep -Seconds 2 }
            if (Test-Path $codeFile) { $code = [int](Get-Content $codeFile -Raw).Trim() }
        } finally { Unregister-ScheduledTask -TaskName $tn -Confirm:$false -ErrorAction SilentlyContinue }
    }
    $sw.Stop()
    # Lecture .NET directe : une chaîne simple, sans les propriétés PowerShell ajoutées par Get-Content.
    $logTail = Get-FixitLogTail -Lines $TailLines -FromByte $logStart
    if (-not $logTail -or $logTail.Count -eq 0) {
        # Fixit n'a rien écrit (option refusée avant le journal, p. ex.) : on consigne la raison connue.
        $raison = "Fixit n'a rien écrit dans son journal ; code de retour " + $(if ($null -eq $code) { 'absent' } else { $code }) + ' : ' + $(if ($null -eq $code) { 'échec ou délai dépassé' } else { $Script:ExitMeaning[[int]$code] })
        $logTail = [string[]]@($raison)
    }
    $stdout = if (Test-Path $out) { [string][IO.File]::ReadAllText($out, [Text.Encoding]::UTF8) } else { '' }
    [pscustomobject]@{
        Mode = $Mode; Method = $used; ExitCode = $code
        ExitMeaning = $(if ($null -eq $code) { 'Pas de code de retour (échec ou délai dépassé)' } else { $Script:ExitMeaning[[int]$code] })
        Seconds = [int]$sw.Elapsed.TotalSeconds
        LogTail = $logTail
        Stdout = $stdout
        Stderr = $(if (Test-Path $err) { [string][IO.File]::ReadAllText($err, [Text.Encoding]::UTF8) } else { '' })
        Json = $(if (-not $NoJson -and $stdout) { try { $stdout | ConvertFrom-Json } catch { $null } } else { $null })
    }
}

# Sortie compacte à rapatrier côté technicien : le JSON de Fixit (objet) est placé tel quel dans le champ Json.
# Paramètres NOMMÉS (jamais de tableau splatté : « -Mode Diagnostic » serait lié comme deux valeurs positionnelles).
function Get-FixitReport {
    [CmdletBinding()]
    param(
        [ValidateSet('Diagnostic', 'Problemes', 'Lister', 'Action')][string]$Mode = 'Diagnostic',
        [string]$ActionId,
        [switch]$Simulation,
        [int]$TimeoutSec = 600,
        [int]$TailLines = 60
    )
    $p = @{ Mode = $Mode; TimeoutSec = $TimeoutSec; TailLines = $TailLines }
    if ($ActionId) { $p['ActionId'] = $ActionId }
    if ($Simulation) { $p['Simulation'] = $true }
    $r = Invoke-Fixit @p
    [pscustomobject]@{ Mode = $r.Mode; Method = $r.Method; ExitCode = $r.ExitCode; ExitMeaning = $r.ExitMeaning; Seconds = $r.Seconds
        Json = $r.Json; LogTail = $r.LogTail; Stderr = $r.Stderr; StdoutIfNotJson = $(if ($r.Json) { '' } else { $r.Stdout }) } | ConvertTo-Json -Depth 20 -Compress
}

# Même résultat, résumé compact (sans le contenu complet du JSON de Fixit).
function Invoke-FixitJson {
    [CmdletBinding()]
    param([ValidateSet('Diagnostic', 'Problemes', 'Lister', 'Action')][string]$Mode = 'Diagnostic', [string]$ActionId, [switch]$Simulation)
    $p = @{ Mode = $Mode }
    if ($ActionId) { $p['ActionId'] = $ActionId }
    if ($Simulation) { $p['Simulation'] = $true }
    Invoke-Fixit @p | ConvertTo-Json -Depth 4 -Compress
}
