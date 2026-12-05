# Tests Pester (v5) : AUCUN ne modifie le système (fichiers temporaires + -DryRun uniquement).
#   Install-Module Pester -Scope CurrentUser -Force -SkipPublisherCheck   (si Pester < 5)
#   Invoke-Pester -Path .\tests
BeforeAll {
    $Script:Root = Split-Path -Parent $PSScriptRoot
    $Script:Main = Join-Path $Script:Root 'Escale.ps1'
    $env:ESCALE_NOMAIN = '1'          # charge les fonctions sans exécuter le script
    . $Script:Main
    $Script:Tmp = Join-Path ([IO.Path]::GetTempPath()) ("arobase-test-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory $Script:Tmp | Out-Null
}
AfterAll { Remove-Item $Script:Tmp -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item Env:ESCALE_NOMAIN -ErrorAction SilentlyContinue }

Describe 'Syntaxe' {
    It 'le script s''analyse sans erreur (PS 5.1)' {
        $e = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($Script:Main, [ref]$null, [ref]$e)
        $e.Count | Should -Be 0
    }
    It 'ne contient aucune clé Tailscale ni clé privée en dur' {
        $t = Get-Content $Script:Main -Raw
        $t | Should -Not -Match 'tskey-(auth|api)-[A-Za-z0-9]{8,}'
        $t | Should -Not -Match 'BEGIN (OPENSSH|RSA|EC) PRIVATE KEY-----\s*[A-Za-z0-9+/]{20,}'
    }
}

Describe 'Hide-Secrets (journal)' {
    It 'masque les clés Tailscale' { Hide-Secrets 'up --auth-key=tskey-auth-kABC123def456-XYZ789' | Should -Not -Match 'XYZ789' }
    It 'masque les clés privées' { Hide-Secrets "-----BEGIN OPENSSH PRIVATE KEY-----`nAAAA`n-----END OPENSSH PRIVATE KEY-----" | Should -Not -Match 'AAAA' }
}

Describe 'Read-PublicKey' {
    It 'accepte ssh-ed25519 et retire le commentaire' {
        $k = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEKEYEXAMPLEKEYEXAMPLEKEYEXAMPLEKEY0 alexandre@pc'
        Read-PublicKey -Inline $k | Should -Be 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEKEYEXAMPLEKEYEXAMPLEKEYEXAMPLEKEY0'
    }
    It 'refuse une clé privée' { { Read-PublicKey -Inline "-----BEGIN OPENSSH PRIVATE KEY-----`nxxx" } | Should -Throw '*PRIVÉE*' }
    It 'refuse un format inconnu' { { Read-PublicKey -Inline 'bonjour' } | Should -Throw }
    It 'exige une clé' { { Read-PublicKey } | Should -Throw }
}

Describe 'Get-SessionCredentials' {
    It 'Manual : refuse une clé mal formée' { { Get-SessionCredentials -Provider Manual -Code 'pas-une-cle' } | Should -Throw }
    It 'Broker : stub non implémenté' { { Get-SessionCredentials -Provider Broker -Code 'ABC123' } | Should -Throw '*non implémenté*' }
}

Describe 'Nom d''hôte Tailscale' {
    It 'respecte support-<pc>-<suffixe>' { New-SupportHostname | Should -Match '^support-[a-z0-9-]+-[a-z0-9]{4}$' }
    It 'est différent à chaque appel' { (New-SupportHostname) | Should -Not -Be (New-SupportHostname) }
}

Describe 'Bloc sshd_config (idempotence)' {
    BeforeEach {
        $Script:SshdConfig = Join-Path $Script:Tmp 'sshd_config'
        Set-Content $Script:SshdConfig @('Port 22', 'Match Group administrators', '  AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys') -Encoding ASCII
    }
    It 'ajoute le bloc en tête, une seule fois, même si relancé' {
        Set-SshdBlock -User 'alex' -ListenIp '100.101.102.103'; Set-SshdBlock -User 'alex' -ListenIp '100.101.102.103'
        $t = Get-Content $Script:SshdConfig
        $t[0] | Should -Be $Script:BlockBegin
        ($t | Where-Object { $_ -eq $Script:BlockBegin }).Count | Should -Be 1
        $t | Should -Contain 'PasswordAuthentication no'
        $t | Should -Contain 'AllowUsers alex'
        $t | Should -Contain 'ListenAddress 100.101.102.103'
    }
    It 'le retrait restaure exactement le fichier d''origine' {
        Set-SshdBlock -User 'alex' -ListenIp $null; Remove-SshdBlock
        (Get-Content $Script:SshdConfig) -join '|' | Should -Be 'Port 22|Match Group administrators|  AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys'
    }
}

Describe 'Clés autorisées' {
    BeforeEach { $Script:AdminKeys = Join-Path $Script:Tmp 'administrators_authorized_keys'; Remove-Item $Script:AdminKeys -ErrorAction SilentlyContinue }
    It 'retire seulement notre clé et conserve les autres' {
        Set-Content $Script:AdminKeys 'ssh-ed25519 AAAAOTHERKEYOTHERKEY autre@poste' -Encoding ASCII
        Mock Set-AdminKeyAcl {}
        Add-AuthorizedKey -PublicKey 'ssh-ed25519 AAAAOURKEYOURKEYOURKEY'
        (Get-Content $Script:AdminKeys).Count | Should -Be 2
        Remove-AuthorizedKey
        (Get-Content $Script:AdminKeys) | Should -Be 'ssh-ed25519 AAAAOTHERKEYOTHERKEY autre@poste'
    }
    It 'supprime le fichier s''il ne contenait que notre clé' {
        Mock Set-AdminKeyAcl {}
        Add-AuthorizedKey -PublicKey 'ssh-ed25519 AAAAOURKEYOURKEYOURKEY'; Remove-AuthorizedKey
        Test-Path $Script:AdminKeys | Should -BeFalse
    }
}

Describe '-DryRun de bout en bout (processus séparé, ne modifie rien)' {
    BeforeAll {
        $Script:Pub = Join-Path $Script:Tmp 'test.pub'
        Set-Content $Script:Pub 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEKEYEXAMPLEKEYEXAMPLEKEYEXAMPLEKEY0 test' -Encoding ASCII
        $Script:LogBefore = if (Test-Path (Join-Path $env:ProgramData 'Escale\session.log')) { (Get-Item (Join-Path $env:ProgramData 'Escale\session.log')).Length } else { -1 }
        $Script:Out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script:Main -DryRun -NoGui -AuthKey 'tskey-auth-kTESTTESTTEST-SECRETSECRETSECRET' -PublicKeyFile $Script:Pub 2>&1 | Out-String
    }
    It 'décrit les étapes' { $Script:Out | Should -Match '\[SIMULATION\]' }
    It 'décrit pare-feu, sshd, tailscale, tâche de secours' {
        $Script:Out | Should -Match 'pare-feu|Pare-feu'; $Script:Out | Should -Match 'sshd'; $Script:Out | Should -Match 'tailscale up'; $Script:Out | Should -Match 'tâche planifiée'
    }
    It 'n''affiche jamais la clé' { $Script:Out | Should -Not -Match 'SECRETSECRET' }
    It 'n''écrit rien dans le journal ni ne crée l''état' {
        Test-Path (Join-Path $env:ProgramData 'Escale\state.json') | Should -BeFalse
        $now = if (Test-Path (Join-Path $env:ProgramData 'Escale\session.log')) { (Get-Item (Join-Path $env:ProgramData 'Escale\session.log')).Length } else { -1 }
        $now | Should -Be $Script:LogBefore
    }
    It '-Cleanup -DryRun ne modifie rien non plus' {
        $o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script:Main -Cleanup -DryRun -NoGui 2>&1 | Out-String
        $o | Should -Match 'SIMULATION'
    }
}
