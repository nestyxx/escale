<#
 À exécuter DANS UNE SESSION SSH sur la VM/le poste de test (pas en local) pour répondre à la question :
 « Fixit --silencieux / --diagnostic fonctionnent-ils sans bureau (session 0) ? »
 Lecture seule (--diagnostic, --problemes, --lister, --simulation). Résultat à copier dans claude-side/README ou CHECKLIST.
#>
. "$env:ProgramData\Escale\Invoke-Fixit.ps1"
Install-Fixit | Out-Null
"Session : $([Diagnostics.Process]::GetCurrentProcess().SessionId)  Utilisateur : $(whoami)  Elevé : $(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators'))"
foreach ($m in 'Direct', 'Task') {
    foreach ($mode in 'Lister', 'Diagnostic', 'Problemes') {
        $r = Invoke-Fixit -Mode $mode -Method $m -TimeoutSec 180
        '{0,-7} {1,-11} code={2} ({3}) {4}s stdout={5}o log={6}l' -f $m, $mode, $r.ExitCode, $r.ExitMeaning, $r.Seconds, $r.Stdout.Length, $r.LogTail.Count
    }
}
$r = Invoke-Fixit -Mode Action -ActionId 'rapide.reseau' -Simulation -Method Auto
"Simulation rapide.reseau : méthode=$($r.Method) code=$($r.ExitCode)"
