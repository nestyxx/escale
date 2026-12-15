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

Describe 'Wait-EscaleSession annulée' {
    It 'sort avec « Session annulée » quand la clé jetable a disparu, sans accuser Tailscale' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        function Get-EscaleConfig { [pscustomobject]@{ brokerUrl = 'https://exemple.test/escale'; token = 'jeton-fictif' } }
        $s = [pscustomobject]@{ Code = '123456'; Key = (Join-Path ([IO.Path]::GetTempPath()) 'cle-inexistante-xyz'); Host = 'escale-123456' }
        $m = $null; try { Wait-EscaleSession $s -TimeoutMin 1 -PollSec 1 } catch { $m = $_.Exception.Message }
        if (-not $m -or $m -notmatch 'Session annulée') { throw "message : $m" }
        if ($m -match 'Tailscale') { throw 'ne doit pas accuser Tailscale' }
    }
}

Describe 'Bruit SSH et known_hosts' {
    It 'filtre les avertissements sans masquer les vraies erreurs' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $sortie = @("Warning: Permanently added 'escale-123456' (ED25519) to the list of known hosts.", '** WARNING: connection is not using a post-quantum key exchange algorithm.', 'Permission denied (publickey).', 'hostname-fictif') | Remove-SshNoise
        if (@($sortie).Count -ne 2 -or $sortie[0] -notmatch 'Permission denied' -or $sortie[1] -ne 'hostname-fictif') { throw "sortie : $($sortie -join ' / ')" }
    }
    It 'purge l''entrée de la session dans known_hosts' {
        . (Join-Path $dossier 'Escale-Session.ps1')
        $dir = Join-Path ([IO.Path]::GetTempPath()) ('kh-' + [guid]::NewGuid().ToString('N').Substring(0, 6)); New-Item -ItemType Directory $dir | Out-Null
        $k = Join-Path $dir 'k'; & ssh-keygen.exe -q -t ed25519 -N '""' -f $k | Out-Null
        $pub = (Get-Content "$k.pub" -Raw).Trim() -replace ' [^ ]+$', ''
        Set-Content (Join-Path $dir 'known_hosts') -Value @("escale-111111 $pub", "escale-222222 $pub") -Encoding ASCII
        $script:ConfDir = $dir
        Remove-EscaleSession ([pscustomobject]@{ Key = (Join-Path $dir 'absente'); Host = 'escale-111111' })
        $reste = Get-Content (Join-Path $dir 'known_hosts') -Raw
        Remove-Item $dir -Recurse -Force
        if ($reste -match 'escale-111111' -or $reste -notmatch 'escale-222222') { throw "known_hosts : $reste" }
    }
}

Describe 'Masquage des secrets' {
    It 'masque clés Tailscale/Headscale, clés privées, Bearer et mots de passe' {
        . (Join-Path $dossier 'Escale-Rapport.ps1')
        $txt = "cle $("tskey-" + "auth-kEXEMPLE-ABC123") puis $("hskey-" + "auth-HEXEMPLE-ZZ987")`n-----BEGIN OPENSSH PRIVATE KEY-----`nAAAAfictif`n-----END OPENSSH PRIVATE KEY-----`nAuthorization: Bearer abcdefgh12345678`nNew-LocalUser -Password 'MotDePasseFictif1!'`nsecret=valeurfictive"
        $r = Hide-EscaleSecrets $txt
        foreach ($interdit in 'kEXEMPLE', 'HEXEMPLE', 'AAAAfictif', 'abcdefgh12345678', 'MotDePasseFictif1', 'valeurfictive') { if ($r.Texte -match [regex]::Escape($interdit)) { throw "non masqué : $interdit" } }
        if ($r.Masques.Count -lt 4) { throw "masques signalés : $($r.Masques.Count)" }
    }
    It 'laisse intact un texte sans secret' {
        . (Join-Path $dossier 'Escale-Rapport.ps1')
        $r = Hide-EscaleSecrets "FIN | code 0 | duree 3 s"
        if ($r.Texte -ne "FIN | code 0 | duree 3 s" -or $r.Masques.Count -ne 0) { throw 'texte altéré' }
    }
}

Describe 'Rapport PDF' {
    It 'assemble le HTML avec annexes, pied et sections « non renseigné »' {
        . (Join-Path $dossier 'Escale-Rapport.ps1')
        $d = Get-Content (Join-Path $dossier 'exemples/donnees-fictives.json') -Raw -Encoding UTF8
        $h = New-EscaleReportHtml -Donnees $d
        foreach ($attendu in 'Rapport d''intervention à distance', 'Annexe A', 'Annexe B', 'ARO-EXEMPLE-0001', 'Entreprise Exemple', 'counter(page)', 'Sortie JSON du diagnostic Fixit') { if ($h -notmatch [regex]::Escape($attendu)) { throw "absent : $attendu" } }
        foreach ($etiquette in 'Fixit', 'Commande libre', 'Hypoth&egrave;se non v&eacute;rifi&eacute;e', 'V&eacute;rifi&eacute;') { if ($h -notmatch [regex]::Escape($etiquette)) { throw "étiquette absente du rapport : $etiquette" } }
        if ($h -match 'kEXEMPLE123' -or $h -match 'abcdefgh12345678') { throw 'secret non masqué dans le HTML' }
        $vide = New-EscaleReportHtml -Donnees '{"Meta":{"Client":"X"}}'
        if (([regex]::Matches($vide, 'non renseigné')).Count -lt 5) { throw 'sections vides sans « non renseigné »' }
    }
    It 'produit un PDF de plusieurs pages (si Edge ou Chrome est présent)' {
        . (Join-Path $dossier 'Escale-Rapport.ps1')
        if (-not (Find-EscaleBrowser)) { return }
        $d = Get-Content (Join-Path $dossier 'exemples/donnees-fictives.json') -Raw -Encoding UTF8
        $out = Join-Path ([IO.Path]::GetTempPath()) ('pdf-test-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
        $r = New-EscaleReport -Donnees $d -Sortie $out -SansApercus
        $ok = (Test-Path $r.Pdf) -and $r.Pages -ge 4
        Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
        if (-not $ok) { throw "pages : $($r.Pages)" }
    }
}

Describe 'Clé jetable sans phrase secrète (Windows PowerShell 5.1 et PowerShell 7)' {
    $script = Join-Path $PSScriptRoot 'Verifier-Cle-Jetable.ps1'
    It 'se charge sans phrase secrète sous Windows PowerShell 5.1' {
        $r = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0 -or $r -notmatch 'OK') { throw "clé avec phrase secrète : $r" }
    }
    It 'se charge sans phrase secrète sous PowerShell 7 (si présent)' {
        $pwsh = Get-Command pwsh.exe -ErrorAction SilentlyContinue
        if (-not $pwsh) { return }
        $r = (& $pwsh.Source -NoProfile -File $script 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0 -or $r -notmatch 'OK') { throw "clé avec phrase secrète : $r" }
    }
}
