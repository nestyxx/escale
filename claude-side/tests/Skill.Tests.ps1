# Tests du skill support-arobase (Pester 3, 4 ou 5). Lancement : Invoke-Pester .\tests
# Aucune donnée réelle : faux Invoke-Fixit, faux JSON.
$dossier = Join-Path (Split-Path -Parent $PSScriptRoot) 'skill/support-arobase'

Describe 'Get-FixitReport' {
    It 'transmet -Mode comme paramètre nommé et rend un JSON valide' {
        . (Join-Path $dossier 'Invoke-Fixit.ps1')
        $global:recu = $null
        function Invoke-Fixit { param([string]$Mode, [string]$ActionId, [switch]$Simulation, [int]$TimeoutSec, [int]$TailLines)
            $global:recu = @{ Mode = $Mode; ActionId = $ActionId; Simulation = [bool]$Simulation }
            [pscustomobject]@{ Mode = $Mode; Method = 'Direct'; ExitCode = 0; ExitMeaning = 'Tout va bien'; Seconds = 1
                Json = [pscustomobject]@{ schema = 1 }; LogTail = [string[]]@('a'); Stdout = '{}'; Stderr = '' } }
        $txt = Get-FixitReport -Mode Lister
        $o = $txt | ConvertFrom-Json
        if ($global:recu.Mode -ne 'Lister') { throw "Mode reçu : '$($global:recu.Mode)'" }
        if ($o.ExitCode -ne 0 -or $o.Json.schema -ne 1) { throw 'JSON de sortie inattendu' }
    }
    It 'transmet ActionId et Simulation' {
        . (Join-Path $dossier 'Invoke-Fixit.ps1')
        $global:recu = $null
        function Invoke-Fixit { param([string]$Mode, [string]$ActionId, [switch]$Simulation, [int]$TimeoutSec, [int]$TailLines)
            $global:recu = @{ Mode = $Mode; ActionId = $ActionId; Simulation = [bool]$Simulation }
            [pscustomobject]@{ Mode = $Mode; Method = 'Direct'; ExitCode = 0; ExitMeaning = ''; Seconds = 1; Json = [pscustomobject]@{}; LogTail = @(); Stdout = ''; Stderr = '' } }
        $null = Get-FixitReport -Mode Action -ActionId 'rapide.reseau' -Simulation
        if ($global:recu.ActionId -ne 'rapide.reseau' -or -not $global:recu.Simulation -or $global:recu.Mode -ne 'Action') { throw 'paramètres mal transmis' }
    }
    It 'refuse un mode inconnu' {
        . (Join-Path $dossier 'Invoke-Fixit.ps1')
        $erreur = $null; try { Get-FixitReport -Mode Nimporte } catch { $erreur = $_ }
        if (-not $erreur) { throw 'aucune erreur pour un mode invalide' }
    }
}

Describe 'ConvertFrom-FixitReport' {
    It 'décode une sortie valide' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $o = ConvertFrom-FixitReport -Text '{"Mode":"Lister","Method":"Direct","ExitCode":0,"ExitMeaning":"ok","Json":{"schema":1},"LogTail":[],"Stderr":""}' -SshExitCode 0
        if ($o.ExitCode -ne 0 -or $o.Json.schema -ne 1) { throw 'décodage incorrect' }
    }
    It 'ignore les lignes parasites avant le JSON' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $o = ConvertFrom-FixitReport -Text ("AVERTISSEMENT : x`n" + '{"Mode":"Diagnostic","ExitCode":0,"Json":{"a":1}}') -SshExitCode 0
        if ($o.Mode -ne 'Diagnostic') { throw 'ligne JSON non retrouvée' }
    }
    It 'lève une erreur claire pour un JSON invalide' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $m = $null; try { ConvertFrom-FixitReport -Text 'Impossible de valider l''argument' -SshExitCode 1 } catch { $m = $_.Exception.Message }
        if (-not $m -or $m -notmatch 'illisible' -or $m -notmatch 'code SSH 1') { throw "message : $m" }
    }
    It 'lève une erreur quand tous les champs valent null' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $m = $null; try { ConvertFrom-FixitReport -Text '{"Mode":null,"Method":null,"ExitCode":null,"Json":null}' -SshExitCode 0 } catch { $m = $_.Exception.Message }
        if (-not $m -or $m -notmatch 'Mode absent') { throw "message : $m" }
    }
    It 'lève une erreur sans code de retour ou sans JSON' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $m = $null; try { ConvertFrom-FixitReport -Text '{"Mode":"Lister","ExitCode":null,"Json":null,"LogTail":["x"]}' -SshExitCode 0 } catch { $m = $_.Exception.Message }
        if (-not $m -or $m -notmatch 'aucun code de retour') { throw "message : $m" }
        $m = $null; try { ConvertFrom-FixitReport -Text '{"Mode":"Lister","ExitCode":1,"ExitMeaning":"échec","Json":null}' -SshExitCode 0 } catch { $m = $_.Exception.Message }
        if (-not $m -or $m -notmatch 'aucune sortie JSON') { throw "message : $m" }
    }
}
