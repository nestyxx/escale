<#
 Rapport PDF de fin d'intervention (côté TECHNICIEN) : HTML + CSS d'impression convertis en PDF par Microsoft Edge (mode
 headless). Tout ce dont le rapport a besoin vit dans le dossier du skill (assets/ : logo, polices, CSS) : la génération se
 fait hors ligne.
 Fonctions :
   Hide-EscaleSecrets     -> masque jetons, clés, mots de passe dans un texte ; renvoie le texte et ce qui a été masqué
   New-EscaleReportHtml   -> assemble le document HTML à partir des données (sans rien écrire)
   Find-EscaleBrowser     -> Edge (ou Chrome en repli)
   New-EscaleReport       -> HTML -> PDF dans ~/Documents/Arobase/Rapports, contrôle des pages, aperçus PNG
 Le rapport contient des données du client : il n'est jamais commité ni envoyé au client sans accord explicite.
#>
$script:RapportDir = $PSScriptRoot
$script:CouleurUrgence = @{ 'OK' = 'ok'; 'A_SURVEILLER' = 'warn'; 'A_CORRIGER' = 'bad' }
$script:LibelleUrgence = @{ 'OK' = 'OK'; 'A_SURVEILLER' = 'À surveiller'; 'A_CORRIGER' = 'À corriger' }

function Get-EscaleSkillVersion {
  $f = Join-Path $script:RapportDir 'VERSION'
  if (Test-Path $f) { (Get-Content $f -Raw).Trim() } else { 'inconnue' }
}

function ConvertTo-HtmlText {
  param([AllowNull()]$Text)
  if ($null -eq $Text -or "$Text" -eq '') { return '' }
  [System.Net.WebUtility]::HtmlEncode([string]$Text)
}

function Hide-EscaleSecrets {
  # Masque les secrets avant insertion dans un rapport : clés de pré-autorisation (hskey-…, tskey-…), clés privées OpenSSH, en-têtes
  # Authorization/Bearer, jeton technicien, mots de passe passés en argument. Renvoie { Texte; Masques } (Masques = types et nombres).
  param([AllowNull()][string]$Text)
  $masques = [ordered]@{}
  if (-not $Text) { return [pscustomobject]@{ Texte = ''; Masques = $masques } }
  $regles = @(
    @{ Nom = 'clé privée'; Motif = '-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----'; Par = '[CLÉ PRIVÉE MASQUÉE]' },
    @{ Nom = 'clé Tailscale'; Motif = 'tskey-[A-Za-z0-9_-]+'; Par = 'tskey-[MASQUÉ]' },
    @{ Nom = 'clé Headscale'; Motif = 'hskey-[A-Za-z0-9_-]+'; Par = 'hskey-[MASQUÉ]' },
    @{ Nom = 'en-tête Authorization'; Motif = '(?i)(authorization\s*[:=]\s*)(bearer\s+)?[^\s"'']+'; Par = '$1[MASQUÉ]' },
    @{ Nom = 'jeton Bearer'; Motif = '(?i)\bbearer\s+[A-Za-z0-9._~+/=-]{8,}'; Par = 'Bearer [MASQUÉ]' },
    @{ Nom = 'mot de passe'; Motif = '(?i)(-password|-passwd|\bpassword|\bpasswd|\bpwd|mot de passe)(\s*[=:]\s*|\s+)(''[^'']*''|"[^"]*"|[^\s;|&]+)'; Par = '$1$2[MASQUÉ]' },
    @{ Nom = 'jeton ou secret'; Motif = '(?i)\b(token|secret|api[_-]?key|jeton)\b(\s*[=:]\s*)(''[^'']*''|"[^"]*"|[^\s;|&,]+)'; Par = '$1$2[MASQUÉ]' }
  )
  foreach ($r in $regles) {
    $n = [regex]::Matches($Text, $r.Motif).Count
    if ($n -gt 0) { $masques[$r.Nom] = $n; $Text = [regex]::Replace($Text, $r.Motif, $r.Par) }
  }
  [pscustomobject]@{ Texte = $Text; Masques = $masques }
}

function Find-EscaleBrowser {
  $c = @(
    "$env:ProgramFiles (x86)\Microsoft\Edge\Application\msedge.exe", "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe", "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
    "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
  )
  foreach ($p in $c) { if ($p -and (Test-Path $p)) { return $p } }
  $null
}

function ConvertTo-FileUri { param([string]$Path) ([Uri](Resolve-Path $Path).Path).AbsoluteUri }

function Get-RapportList {
  # Normalise une valeur « liste » : null, objet seul ou tableau -> tableau.
  param($Valeur)
  if ($null -eq $Valeur) { return @() }
  @($Valeur)
}

function New-HtmlTable {
  param([string[]]$Entetes, [object[]]$Lignes, [string]$Classe = 'tab')
  $h = "<table class=`"$Classe`"><thead><tr>" + (($Entetes | ForEach-Object { "<th>$(ConvertTo-HtmlText $_)</th>" }) -join '') + '</tr></thead><tbody>'
  foreach ($l in $Lignes) { $h += '<tr>' + (($l | ForEach-Object { "<td>$($_)</td>" }) -join '') + '</tr>' }
  $h + '</tbody></table>'
}

function New-EscaleReportHtml {
  # Assemble le document HTML complet. $Donnees : objet (ou JSON) – voir docs du skill (README) pour la structure.
  # Chaque section vide devient « non renseigné ». Les journaux passent par Hide-EscaleSecrets (masques signalés dans l'annexe).
  param([Parameter(Mandatory)]$Donnees, [string]$AssetsDir = (Join-Path $script:RapportDir 'assets'))
  if ($Donnees -is [string]) { $Donnees = $Donnees | ConvertFrom-Json }
  $vide = '<p class="vide">non renseigné</p>'
  $m = $Donnees.Meta
  $client = ConvertTo-HtmlText $(if ($m.Client) { $m.Client } else { 'non renseigné' })
  $poste = ConvertTo-HtmlText $(if ($m.Poste) { $m.Poste } else { 'non renseigné' })
  $tech = ConvertTo-HtmlText $(if ($m.Technicien) { $m.Technicien } else { 'non renseigné' })
  $date = if ($m.Date) { [string]$m.Date } else { (Get-Date).ToString('dd/MM/yyyy') }
  $ref = if ($m.Reference) { [string]$m.Reference } else { 'ARO-' + (Get-Date).ToString('yyyyMMdd-HHmm') }
  $version = Get-EscaleSkillVersion
  $css = Get-Content (Join-Path $AssetsDir 'rapport.css') -Raw -Encoding UTF8
  $fonts = ConvertTo-FileUri (Join-Path $AssetsDir 'fonts')
  $css = $css.Replace('{{FONTS}}', $fonts)
  $logo = ConvertTo-FileUri (Join-Path $AssetsDir 'logo-arobase.png')

  # Masquage des secrets dans les journaux et l'audit
  $masquesTotal = [ordered]@{}
  function Add-Masques($r) { foreach ($k in $r.Masques.Keys) { $masquesTotal[$k] = [int]$masquesTotal[$k] + $r.Masques[$k] } }
  $jEscale = Hide-EscaleSecrets ([string]$Donnees.Journaux.Escale); Add-Masques $jEscale
  $jFixit = Hide-EscaleSecrets ([string]$Donnees.Journaux.Fixit); Add-Masques $jFixit
  $auditJson = if ($Donnees.Audit) { ($Donnees.Audit | ConvertTo-Json -Depth 20) } else { '' }
  $jAudit = Hide-EscaleSecrets $auditJson; Add-Masques $jAudit

  # Résumé
  $urg = if ($Donnees.Resume.Urgence) { [string]$Donnees.Resume.Urgence } else { '' }
  $urgCls = if ($script:CouleurUrgence.ContainsKey($urg)) { $script:CouleurUrgence[$urg] } else { 'none' }
  $urgLib = if ($script:LibelleUrgence.ContainsKey($urg)) { $script:LibelleUrgence[$urg] } else { 'non renseigné' }
  $resume = '<div class="carte"><p class="etiq">Problème décrit</p><p>' + $(if ($Donnees.Resume.Probleme) { ConvertTo-HtmlText $Donnees.Resume.Probleme } else { 'non renseigné' }) + '</p>' +
    '<p class="etiq">Conclusion</p><p>' + $(if ($Donnees.Resume.Conclusion) { ConvertTo-HtmlText $Donnees.Resume.Conclusion } else { 'non renseigné' }) + '</p>' +
    "<p class=`"etiq`">Niveau d'urgence</p><p><span class=`"pastille $urgCls`">$urgLib</span></p></div>"

  # Informations du poste
  $posteHtml = ''
  foreach ($s in (Get-RapportList $Donnees.InfosPoste)) {
    $lignes = @(Get-RapportList $s.Lignes | ForEach-Object { , @("<b>$(ConvertTo-HtmlText $_.Libelle)</b>", (ConvertTo-HtmlText $_.Valeur)) })
    $posteHtml += "<h3>$(ConvertTo-HtmlText $s.Titre)</h3>" + $(if ($lignes.Count) { New-HtmlTable @('Élément', 'Valeur') $lignes 'tab kv' } else { $vide })
  }
  if (-not $posteHtml) { $posteHtml = $vide }
  $rubriques = @()
  if ($Donnees.Audit -and $Donnees.Audit.rubriques) {
    $rubriques = @($Donnees.Audit.rubriques | ForEach-Object {
      $cls = if ($_.ok) { 'ok' } else { 'warn' }; $lib = if ($_.ok) { 'OK' } else { 'À voir' }
      , @("<b>$(ConvertTo-HtmlText $_.titre)</b>", "<span class=`"pastille $cls`">$lib</span>", ('<span class="txt">' + (ConvertTo-HtmlText $_.texte) + '</span>'))
    })
  }
  $auditHtml = if ($rubriques.Count) { '<h3>Audit Fixit</h3>' + (New-HtmlTable @('Rubrique', 'État', 'Détail') $rubriques 'tab') } else { '' }

  # Constats par gravité
  $ordre = @{ 'critique' = 0; 'important' = 1; 'moyen' = 2; 'info' = 3 }
  $cons = @(Get-RapportList $Donnees.Constats | Sort-Object { $g = ([string]$_.Gravite).ToLower(); if ($ordre.ContainsKey($g)) { $ordre[$g] } else { 9 } })
  $consHtml = if ($cons.Count) {
    New-HtmlTable @('Gravité', 'Constat', 'Source') @($cons | ForEach-Object {
      $g = ([string]$_.Gravite).ToLower(); $cls = switch ($g) { 'critique' { 'bad' } 'important' { 'bad' } 'moyen' { 'warn' } default { 'ok' } }
      , @("<span class=`"pastille $cls`">$(ConvertTo-HtmlText $(if ($_.Gravite) { $_.Gravite } else { 'info' }))</span>", ("<b>$(ConvertTo-HtmlText $_.Titre)</b><br>" + (ConvertTo-HtmlText $_.Detail)), ((ConvertTo-HtmlText $_.Source) + $(if (([string]$_.Statut) -match 'hypoth') { '<br><span class="pastille warn">Hypoth&egrave;se non v&eacute;rifi&eacute;e</span>' } elseif (([string]$_.Statut) -match 'v.rifi') { '<br><span class="pastille ok">V&eacute;rifi&eacute;</span>' } else { '' })))
    })
  } else { $vide }

  # Actions
  $acts = @(Get-RapportList $Donnees.Actions)
  $actHtml = if ($acts.Count) {
    New-HtmlTable @('Commande ou action', 'Code', 'Résultat', 'Vérification') @($acts | ForEach-Object {
      , @(($(if ($_.Origine) { '<span class="pastille">' + (ConvertTo-HtmlText $_.Origine) + '</span><br>' } else { '' }) + '<code>' + (ConvertTo-HtmlText $_.Commande) + '</code>'), (ConvertTo-HtmlText $_.Code), (ConvertTo-HtmlText $_.Resultat), (ConvertTo-HtmlText $_.Verification))
    })
  } else { $vide }
  $nf = @(Get-RapportList $Donnees.NonFait)
  $nfHtml = '<h3>Ce qui n&rsquo;a pas été fait ou reste à décider</h3>' + $(if ($nf.Count) { '<ul>' + (($nf | ForEach-Object { "<li>$(ConvertTo-HtmlText $_)</li>" }) -join '') + '</ul>' } else { $vide })

  # Conseils
  $co = @(Get-RapportList $Donnees.Conseils | Sort-Object { switch (([string]$_.Priorite).ToLower()) { 'haute' { 0 } 'moyenne' { 1 } 'basse' { 2 } default { 3 } } })
  $coHtml = if ($co.Count) {
    New-HtmlTable @('Priorité', 'Conseil') @($co | ForEach-Object {
      $cls = switch (([string]$_.Priorite).ToLower()) { 'haute' { 'bad' } 'moyenne' { 'warn' } default { 'ok' } }
      , @("<span class=`"pastille $cls`">$(ConvertTo-HtmlText $(if ($_.Priorite) { $_.Priorite } else { 'basse' }))</span>", (ConvertTo-HtmlText $_.Texte))
    })
  } else { $vide }

  # Annexes
  $masqueTxt = if ($masquesTotal.Count) { 'Éléments masqués avant insertion : ' + (($masquesTotal.Keys | ForEach-Object { "$_ ($($masquesTotal[$_]))" }) -join ', ') + '.' } else { 'Aucun secret détecté dans les journaux.' }
  $annA = if ($jEscale.Texte) { '<pre class="journal">' + (ConvertTo-HtmlText $jEscale.Texte) + '</pre>' } else { $vide }
  $annB = if ($jFixit.Texte) { '<pre class="journal">' + (ConvertTo-HtmlText $jFixit.Texte) + '</pre>' } else { $vide }
  $annB2 = if ($jAudit.Texte) { '<h3>Sortie JSON du diagnostic Fixit</h3><pre class="journal">' + (ConvertTo-HtmlText $jAudit.Texte) + '</pre>' } else { '' }

  $footId = "$ref · $client".Replace('"', '').Replace("'", '').Replace('\', '')
  @"
<!DOCTYPE html>
<html lang="fr"><head><meta charset="utf-8"><title>Rapport d'intervention $ref</title>
<style>
$css
@page { @bottom-left { content: "$footId" } @bottom-right { content: "Page " counter(page) " / " counter(pages) } @bottom-center { content: "Rapport v$version" } }
@page cover { @bottom-left { content: none } @bottom-right { content: none } @bottom-center { content: none } }
</style></head><body>
<section class="cover">
  <img class="logo" src="$logo" alt="Arobase">
  <p class="etiq">Assistance à distance</p>
  <h1>Rapport d'intervention à distance</h1>
  <table class="tab kv couv"><tbody>
    <tr><td><b>Client</b></td><td>$client</td></tr>
    <tr><td><b>Poste</b></td><td>$poste</td></tr>
    <tr><td><b>Technicien</b></td><td>$tech</td></tr>
    <tr><td><b>Date</b></td><td>$(ConvertTo-HtmlText $date)</td></tr>
    <tr><td><b>Référence</b></td><td>$(ConvertTo-HtmlText $ref)</td></tr>
  </tbody></table>
  <p class="couv-pied">Arobase SAS · 234 avenue d'Altkirch, 68350 Brunstatt-Didenheim<br>03 67 260 500 · arobase.alsace</p>
</section>
<section class="page"><h2><span class="num">1</span>Résumé de l'intervention</h2>$resume</section>
<section class="page"><h2><span class="num">2</span>Informations du poste</h2>$posteHtml$auditHtml</section>
<section class="suite"><h2><span class="num">3</span>Constats</h2>$consHtml</section>
<section class="suite"><h2><span class="num">4</span>Actions réalisées</h2>$actHtml$nfHtml</section>
<section class="suite"><h2><span class="num">5</span>Conseils et recommandations</h2>$coHtml</section>
<section class="annexe a"><h2><span class="num">A</span>Annexe A : journal complet d'Escale</h2><p class="note">Chronologie de la session : démarrage, étapes, commandes du technicien, transferts, vérifications de fin. $masqueTxt</p>$annA</section>
<section class="annexe b"><h2><span class="num">B</span>Annexe B : journal complet de Fixit</h2>$annB$annB2</section>
</body></html>
"@
}

function New-EscaleReport {
  # Génère le PDF. -Donnees : objet ou JSON (structure décrite dans README.md du skill). Renvoie { Pdf; Pages; Masques; Apercus }.
  param($Session, [Parameter(Mandatory)]$Donnees, [string]$Sortie = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'Arobase\Rapports'), [switch]$SansApercus)
  if ($Donnees -is [string]) { $Donnees = $Donnees | ConvertFrom-Json }
  $nav = Find-EscaleBrowser
  if (-not $nav) { throw "Ni Microsoft Edge ni Google Chrome n'ont été trouvés : impossible de produire le PDF. Installez Edge (présent par défaut sous Windows 11) ou Chrome." }
  New-Item -ItemType Directory -Force $Sortie | Out-Null
  $clientNom = if ($Donnees.Meta.Client) { ([string]$Donnees.Meta.Client -replace '[^A-Za-z0-9._-]+', '-').Trim('-') } else { 'client' }
  $pdf = Join-Path $Sortie ("Rapport-Arobase-$clientNom-" + (Get-Date).ToString('yyyy-MM-dd') + '.pdf')
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ('rapport-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  New-Item -ItemType Directory -Force $tmp | Out-Null
  try {
    $html = New-EscaleReportHtml -Donnees $Donnees
    $f = Join-Path $tmp 'rapport.html'
    [IO.File]::WriteAllText($f, $html, (New-Object Text.UTF8Encoding $false))
    $profil = Join-Path $tmp 'profil'
    $args = @('--headless=new', '--disable-gpu', '--no-pdf-header-footer', "--user-data-dir=$profil", "--print-to-pdf=$pdf", (ConvertTo-FileUri $f))
    if (Test-Path $pdf) { Remove-Item $pdf -Force }
    $p = Start-Process -FilePath $nav -ArgumentList $args -PassThru -Wait -WindowStyle Hidden
    # Edge peut rendre la main avant la fin de l'écriture : on attend le fichier.
    for ($i = 0; $i -lt 40 -and -not (Test-Path $pdf); $i++) { Start-Sleep -Milliseconds 500 }
    if (-not (Test-Path $pdf) -or (Get-Item $pdf).Length -lt 1000) { throw "Le PDF n'a pas été produit par $([IO.Path]::GetFileName($nav)) (code $($p.ExitCode))." }
    $pages = Get-EscalePdfPages $pdf
    $apercus = @()
    if (-not $SansApercus) { $apercus = New-EscalePreviews -Html $html -Nav $nav -Dossier $Sortie -Base ([IO.Path]::GetFileNameWithoutExtension($pdf)) -Tmp $tmp }
    $mas = [ordered]@{}
    foreach ($t in @([string]$Donnees.Journaux.Escale, [string]$Donnees.Journaux.Fixit, $(if ($Donnees.Audit) { $Donnees.Audit | ConvertTo-Json -Depth 20 } else { '' }))) {
      $r = Hide-EscaleSecrets $t; foreach ($k in $r.Masques.Keys) { $mas[$k] = [int]$mas[$k] + $r.Masques[$k] }
    }
    [pscustomobject]@{ Pdf = $pdf; Pages = $pages; Masques = $mas; Apercus = $apercus }
  } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Get-EscalePdfPages {
  # Compte les pages d'un PDF sans dépendance : objets « /Type /Page » (hors « /Pages »).
  param([Parameter(Mandatory)][string]$Path)
  $txt = [Text.Encoding]::GetEncoding(28591).GetString([IO.File]::ReadAllBytes($Path))
  [regex]::Matches($txt, '/Type\s*/Page(?![s\w])').Count
}

function New-EscalePreviews {
  # Aperçus PNG (page de garde, début d'une annexe) rendus par le navigateur pour validation visuelle avant présentation.
  param($Html, $Nav, $Dossier, $Base, $Tmp)
  $res = @()
  foreach ($v in @(@('couverture', 'section.cover'), @('annexe', 'section.annexe'))) {
    $cache = if ($v[0] -eq 'couverture') { 'section.page, section.annexe' } else { 'section.cover, section.page, section.annexe.b' }
    $h = $Html.Replace('</style>', "body{background:#fff} $cache { display:none !important } section.annexe.a { max-height:255mm; overflow:hidden } body{width:210mm;padding:14mm}</style>")
    $f = Join-Path $Tmp ("apercu-$($v[0]).html"); [IO.File]::WriteAllText($f, $h, (New-Object Text.UTF8Encoding $false))
    $png = Join-Path $Dossier "$Base-apercu-$($v[0]).png"
    $a = @('--headless=new', '--disable-gpu', '--hide-scrollbars', "--user-data-dir=$(Join-Path $Tmp 'profil-apercu')", '--window-size=794,1123', "--screenshot=$png", (ConvertTo-FileUri $f))
    Start-Process -FilePath $Nav -ArgumentList $a -Wait -WindowStyle Hidden | Out-Null
    for ($i = 0; $i -lt 20 -and -not (Test-Path $png); $i++) { Start-Sleep -Milliseconds 500 }
    if (Test-Path $png) { $res += $png }
  }
  $res
}

function Test-EscaleSkill {
  # Vérifie les prérequis du skill et génère un PDF FICTIF de contrôle (chaîne complète, hors ligne). N'affiche jamais le jeton.
  param([switch]$SansPdf)
  $res = New-Object System.Collections.Generic.List[object]
  function Add-Verif($nom, $ok, $detail) { $res.Add([pscustomobject]@{ Verification = $nom; Etat = $(if ($ok) { 'OK' } else { 'MANQUE' }); Detail = $detail }) }
  $build = [Environment]::OSVersion.Version.Build
  Add-Verif 'Windows 11' ($build -ge 22000) "build $build"
  $nav = Find-EscaleBrowser
  Add-Verif 'Edge ou Chrome (PDF)' ([bool]$nav) $(if ($nav) { $nav } else { 'installez Microsoft Edge ou Google Chrome' })
  $ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue; $scp = Get-Command scp.exe -ErrorAction SilentlyContinue
  Add-Verif 'ssh.exe et scp.exe' ([bool]($ssh -and $scp)) $(if ($ssh -and $scp) { $ssh.Source } else { "ajoutez la fonctionnalité Windows « Client OpenSSH »" })
  $ts = Get-Command tailscale.exe -ErrorAction SilentlyContinue
  if (-not $ts -and (Test-Path "$env:ProgramFiles\Tailscale\tailscale.exe")) { $ts = Get-Item "$env:ProgramFiles\Tailscale\tailscale.exe" }
  $tsDetail = 'Tailscale non installé'; $tsOk = $false
  if ($ts) { $exe = if ($ts.Source) { $ts.Source } else { $ts.FullName }; try { $j = (& $exe status --json 2>$null | ConvertFrom-Json); $tsOk = ($j.BackendState -eq 'Running'); $tsDetail = "état : $($j.BackendState)" } catch { $tsDetail = 'état illisible' } }
  Add-Verif 'Tailscale connecté au réseau Arobase' $tsOk $tsDetail
  $cfg = Join-Path $script:ConfDir 'config.json'; $cfgOk = $false; $cfgDetail = "absent : $cfg"
  if (Test-Path $cfg) { try { $c = Get-Content $cfg -Raw | ConvertFrom-Json; $cfgOk = [bool]($c.brokerUrl -and $c.token); $cfgDetail = if ($cfgOk) { 'brokerUrl et token présents (non affichés)' } else { 'brokerUrl ou token manquant' } } catch { $cfgDetail = 'JSON invalide' } }
  Add-Verif 'Configuration technicien' $cfgOk $cfgDetail
  $assets = Join-Path $script:RapportDir 'assets'
  $manquants = @('logo-arobase.png', 'rapport.css', 'fonts\SpaceGrotesk-VF.ttf', 'fonts\Inter-VF.ttf', 'fonts\JetBrainsMono-VF.ttf') | Where-Object { -not (Test-Path (Join-Path $assets $_)) }
  Add-Verif 'Logo, CSS et polices du rapport' (-not $manquants) $(if ($manquants) { 'manquants : ' + ($manquants -join ', ') } else { 'complets' })
  Add-Verif 'Version du skill' $true (Get-EscaleSkillVersion)
  if (-not $SansPdf -and $nav) {
    try {
      $d = Get-Content (Join-Path $script:RapportDir 'exemples\donnees-fictives.json') -Raw -Encoding UTF8
      $out = Join-Path ([IO.Path]::GetTempPath()) ('controle-escale-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
      $r = New-EscaleReport -Donnees $d -Sortie $out -SansApercus
      Add-Verif 'PDF fictif de contrôle' ($r.Pages -ge 4) "$($r.Pages) pages : $($r.Pdf)"
    } catch { Add-Verif 'PDF fictif de contrôle' $false $_.Exception.Message }
  }
  $res
}
