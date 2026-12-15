//! Cycle de vie d'une session : démarrage (avec retour arrière) et nettoyage idempotent.
use crate::{account, sshcfg, tempuser, util::*};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    fs,
    os::windows::process::CommandExt,
    path::PathBuf,
    process::Command,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

pub const TASK: &str = "Escale-Cleanup";
pub const FW_RULE: &str = "Escale SSH (Tailscale uniquement)";
pub const DEFAULT_MAX: u32 = 120;

#[derive(Serialize, Deserialize, Default, Clone, Debug)]
#[serde(default)]
pub struct State {
    pub started_ms: i64,
    pub expires_ms: i64,
    pub installed_tailscale: bool,
    pub installed_openssh: bool,
    /// Services Windows requis par Tailscale que l'administrateur du poste avait DÉSACTIVÉS et qu'Escale a remis en « Manuel » le temps de la session (à remettre sur « Désactivé » au nettoyage).
    pub svc_reenabled: Vec<String>,
    /// Comment OpenSSH Server a été installé : « msi », « winget » ou « windows » (vide : inconnu ou non installé par Escale).
    pub openssh_how: String,
    pub sshd_prev_start: String,
    pub sshd_prev_running: bool,
    pub default_fw_was_enabled: bool,
    pub ts_hostname: String,
    pub ts_dns: String,
    pub ts_ip: String,
    pub allow_user: String,
    /// Forme du login à saisir par le technicien et type de compte (affichage et journal).
    pub login: String,
    pub account_kind: String,
    /// Compte local temporaire `escale-support` créé par Escale (à supprimer au nettoyage).
    pub temp_account: bool,
    pub active: bool,
}

#[derive(Debug)]
pub struct Config {
    pub pubkey: String,
    pub max_minutes: u32,
    pub allow_user: Option<String>,
    /// Nom du poste sur le tailnet (par défaut : aléatoire). Avec un code à 6 chiffres : `escale-<code>`.
    pub host: Option<String>,
    /// Serveur de contrôle Headscale (renvoyé par le broker avec la clé). None : clé Tailscale classique (tests).
    pub login_server: Option<String>,
}

pub fn now_ms() -> i64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0) }

pub fn load_state() -> Option<State> { serde_json::from_str(&fs::read_to_string(state_file()).ok()?).ok() }
fn save_state(s: &State) {
    if dry() { return; }
    if let Ok(j) = serde_json::to_string_pretty(s) { let _ = fs::write(state_file(), j); }
}

fn hostname() -> String {
    let pc: String = std::env::var("COMPUTERNAME").unwrap_or_else(|_| "pc".into()).to_lowercase()
        .chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').take(20).collect();
    let mut x = (now_ms() as u64) ^ ((std::process::id() as u64) << 20) ^ 0x9E37_79B9_7F4A_7C15;
    let mut suf = String::new();
    for _ in 0..4 {
        x ^= x << 13; x ^= x >> 7; x ^= x << 17;
        suf.push(b"abcdefghijklmnopqrstuvwxyz0123456789"[(x % 36) as usize] as char);
    }
    format!("support-{pc}-{suf}")
}

/// `tailscale status --json` (stdout seul), ou None.
fn ts_json() -> Option<Value> {
    let exe = tailscale_exe();
    if !exe.exists() { return None; }
    let out = Command::new(exe).args(["status", "--json"]).creation_flags(0x0800_0000).output().ok()?;
    serde_json::from_slice(&out.stdout).ok()
}

/// Enveloppe SSH : sshd lance Escale.exe (copie de secours signee) qui journalise chaque commande du technicien
/// (et l'affiche au client) avant de l'executer.
fn force_command() -> String {
    format!("\"{}\" --ssh-wrapper", bin_dir().join("Escale.exe").display())
}

fn read(p: &PathBuf) -> String { fs::read_to_string(p).unwrap_or_default() }

// ---------------------------------------------------------------------------------------------
// DÉMARRAGE
// ---------------------------------------------------------------------------------------------
/// Message clair quand OpenSSH Server ne peut être installé par aucun des trois moyens (MSI Microsoft, winget, composant Windows).
pub fn explain_openssh_failure(e: String) -> String {
    let l = e.to_lowercase();
    let detail: String = e.chars().take(420).collect();
    if l.contains("sources sont introuvables") || l.contains("source files could not be found") || l.contains("0x800f0950") || l.contains("0x800f081f") || l.contains("0x800f0954") || l.contains("0x800f0906") || l.contains("0x8024") {
        format!("OpenSSH Server n'a pu être installé ni par téléchargement direct, ni par winget, ni par Windows (fichiers sources introuvables). Causes fréquentes : accès à github.com bloqué par le réseau ou un filtre, Windows Update ou serveur WSUS restreint, composants Windows endommagés. Le technicien peut installer OpenSSH Server à la main puis relancer Escale. Détail : {detail}")
    } else { e }
}

pub fn start(cfg: &Config, key: &str, progress: &dyn Fn(&str)) -> Result<State, String> {
    if !dry() && !sshcfg::valid_authkey(key) { return Err("Ce code de session n'a pas le bon format.".into()); }
    let pubkey = sshcfg::validate_pubkey(&cfg.pubkey)?;
    if load_state().map(|s| s.active).unwrap_or(false) { return Err("Une session est déjà active. Fermez-la d'abord.".into()); }
    let rest = leftovers();
    if !rest.is_empty() {
        journal(&format!("RESTES detectes d'une session precedente : {} ; nettoyage avant de commencer", rest.join(", ")));
        cleanup();
        let tout = leftovers();
        // Un simple dossier de profil résiduel (sans compte) n'ouvre aucun accès : on le signale mais on ne bloque pas la session.
        let (profil, encore): (Vec<String>, Vec<String>) = tout.into_iter().partition(|l| l.starts_with("profil temporaire"));
        if !profil.is_empty() { journal("AVERTISSEMENT : un dossier de profil temporaire résiduel n'a pas pu être supprimé (sans compte associé) ; session poursuivie"); warn("Dossier de profil temporaire résiduel non supprimé (sans danger : aucun compte associé)."); }
        if !encore.is_empty() { return Err(format!("Des restes d'une session précédente n'ont pas pu être supprimés ({}). Contactez le technicien.", encore.join(", "))); }
    }
    if let Some(j) = ts_json() {
        let b = j["BackendState"].as_str().unwrap_or("");
        if b == "Running" || b == "Starting" {
            return Err("Tailscale est déjà connecté à un autre réseau sur ce poste. Arrêt pour ne pas le perturber : contactez le technicien.".into());
        }
    }
    let pc = std::env::var("COMPUTERNAME").unwrap_or_default();
    let acct = match &cfg.allow_user {
        Some(u) if !u.is_empty() => account::parse(u, &pc),
        _ => account::effective(),
    };
    let user = acct.allow_users(); // motif AllowUsers : noms en minuscules, comme les calcule sshd
    let host = match cfg.host.as_deref() {
        Some(h) if !h.is_empty() && h.len() <= 40 && h.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') => h.to_string(),
        _ => hostname(),
    };
    let max = cfg.max_minutes.clamp(5, 480);
    let mut st = State { started_ms: now_ms(), expires_ms: now_ms() + max as i64 * 60_000, allow_user: user.clone(), login: acct.login.clone(), account_kind: acct.kind_label().to_string(), temp_account: acct.kind == account::Kind::TempSupport, ts_hostname: host.clone(), ..Default::default() };
    journal(&format!("DEMARRAGE Escale {} - session de {max} min maximum, poste {}", env!("CARGO_PKG_VERSION"), std::env::var("COMPUTERNAME").unwrap_or_default()));
    info(&format!("Début de session : durée max {max} min, compte SSH '{user}', hôte '{host}'."));
    info(&format!("Compte détecté : {} ; login à saisir par le technicien : '{}' ; motif AllowUsers écrit : '{user}'.", acct.kind_label(), acct.login));
    journal(&format!("COMPTE detecte : {} ; login technicien '{}' ; AllowUsers '{user}'", acct.kind_label(), acct.login));

    if dry() {
        log("DRYRUN", &format!("[SIMULATION] Créer {} (accès SYSTEM + Administrateurs) et state.json", work_dir().display()));
    } else {
        fs::create_dir_all(tmp_dir()).map_err(|e| e.to_string())?;
        lock_dir(&work_dir())?;
        save_state(&st);
    }
    let prog = |m: &str| { progress(m); journal(&format!("ETAPE : {m}")); crate::report::etape(m); };
    match run_steps(&mut st, &pubkey, key, cfg.login_server.as_deref(), &user, &host, max, &prog) {
        Ok(()) => {
            st.active = true;
            if dry() { st.ts_dns = "(simulation)".into(); log("DRYRUN", "[SIMULATION] Afficher le nom du poste et le compte à rebours"); }
            else { save_state(&st); info(&format!("Session ACTIVE : {} ({}), expire dans {max} min.", st.ts_dns, st.ts_ip)); journal(&format!("OUVERTE - technicien Arobase connecte pour {max} min maximum (poste {})", st.ts_hostname)); }
            Ok(st)
        }
        Err(e) => {
            error(&format!("Échec au démarrage : {e} — retour arrière."));
            journal(&format!("ECHEC au demarrage : {}", e.chars().take(300).collect::<String>()));
            crate::report::erreur(&e);
            if !dry() { cleanup(); }
            Err(e)
        }
    }
}

fn run_steps(st: &mut State, pubkey: &str, key: &str, login_server: Option<&str>, user: &str, host: &str, max: u32, progress: &dyn Fn(&str)) -> Result<(), String> {
    // 1. Tâche de secours AVANT toute modification
    progress("Mise en place de la protection de fin de session…");
    let at = (chrono::Local::now() + chrono::Duration::minutes(max as i64)).format("%Y-%m-%dT%H:%M:%S").to_string();
    step(&format!("Tâche planifiée de secours '{TASK}' (SYSTEM) : expiration {at} + au démarrage"), || {
        fs::create_dir_all(bin_dir()).map_err(|e| e.to_string())?;
        let copy = bin_dir().join("Escale.exe");
        fs::copy(std::env::current_exe().map_err(|e| e.to_string())?, &copy).map_err(|e| e.to_string())?;
        // La tâche lance PowerShell : il attend la fin d'Escale (--cleanup) puis supprime lui-même le dossier bin
        // (un exe ne peut pas supprimer le fichier qu'il exécute).
        let cmd = format!(
            "Start-Process -FilePath '{exe}' -ArgumentList '--cleanup' -Wait; Start-Sleep 2; Remove-Item -LiteralPath '{bin}' -Recurse -Force -ErrorAction SilentlyContinue",
            exe = copy.display(), bin = bin_dir().display()
        );
        let arg = format!("-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command \"{cmd}\"");
        ps(&format!(
            "$a=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '{arg}';              $t=@((New-ScheduledTaskTrigger -Once -At ([datetime]'{at}')),(New-ScheduledTaskTrigger -AtStartup));              $p=New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest;              $s=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 15);              Register-ScheduledTask -TaskName '{TASK}' -Action $a -Trigger $t -Principal $p -Settings $s -Force | Out-Null",
            arg = arg.replace('\'', "''")
        )).map(|_| ())
    })?;

    // 2. Tailscale
    // Le MSI de Tailscale refuse de s'installer (erreur 1603, condition de lancement) si l'un de ces services est désactivé.
    // Escale le remet en « Manuel » le temps de la session et l'état d'origine est restauré au nettoyage.
    step("Vérifier les services Windows requis par Tailscale (Dnscache, iphlpsvc, netprofm, WinHttpAutoProxySvc) ; remettre en Manuel ceux qui sont désactivés", || {
        let out = ps(r#"$ch = @(); foreach($n in 'Dnscache','iphlpsvc','netprofm','WinHttpAutoProxySvc'){ $s = Get-Service $n -EA SilentlyContinue; if($s -and $s.StartType -eq 'Disabled'){ $ch += $n } }; $ch -join ',' "#)?;
        let names: Vec<String> = out.split(',').map(|x| x.trim().to_string()).filter(|x| matches!(x.as_str(), "Dnscache" | "iphlpsvc" | "netprofm" | "WinHttpAutoProxySvc")).collect();
        if names.is_empty() { return Ok(()); }
        st.svc_reenabled = names.clone();
        save_state(st);
        journal(&format!("SERVICES desactives par l'administrateur du poste, remis en Manuel le temps de la session : {}", names.join(", ")));
        warn(&format!("Services Windows désactivés sur ce poste et requis par Tailscale : {} (remis en Manuel pendant la session, restaurés à la fin).", names.join(", ")));
        for n in &names { ps(&format!("Set-Service -Name {n} -StartupType Manual; Start-Service -Name {n} -EA SilentlyContinue"))?; }
        Ok(())
    })?;
    progress("Préparation de Tailscale (cela peut prendre une minute)…");
    if tailscale_exe().exists() {
        info("Tailscale déjà installé : conservé à la fin.");
    } else {
        st.installed_tailscale = true;
        save_state(st);
        step("Télécharger Tailscale (pkgs.tailscale.com), vérifier la signature Authenticode, installer (repli winget)", || {
            ps(&format!(r#"
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$arch = if($env:PROCESSOR_ARCHITECTURE -eq 'ARM64'){{'arm64'}}else{{'amd64'}}
$msi = Join-Path '{tmp}' 'tailscale.msi'
try {{
  Invoke-WebRequest -Uri "https://pkgs.tailscale.com/stable/tailscale-setup-latest-$arch.msi" -OutFile $msi -UseBasicParsing
  $sig = Get-AuthenticodeSignature $msi
  if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'Tailscale'){{ throw "Signature invalide ($($sig.Status))" }}
  $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart TS_NOLAUNCH=true" -Wait -PassThru
  if($p.ExitCode -notin 0,3010){{ throw "msiexec $($p.ExitCode)" }}
}} catch {{
  $e1 = $_.Exception.Message
  if(-not (Get-Command winget.exe -EA SilentlyContinue)){{ throw "Installation de Tailscale impossible (winget absent). Telechargement direct : $e1" }}
  $ErrorActionPreference = 'Continue'
  $w = (winget.exe install --id Tailscale.Tailscale -e --silent --accept-package-agreements --accept-source-agreements 2>&1 | Out-String).Trim()
  $wc = $LASTEXITCODE
  $ErrorActionPreference = 'Stop'
  if($wc -ne 0){{ if($w.Length -gt 300){{ $w = $w.Substring(0,300) }}; throw "Installation de Tailscale impossible. Telechargement direct : $e1 ; winget (code $wc) : $w" }}
}} finally {{ Remove-Item $msi -Force -EA SilentlyContinue }}
Start-Service Tailscale -EA SilentlyContinue
"#, tmp = tmp_dir().display()))?;
            if tailscale_exe().exists() { Ok(()) } else { Err("Tailscale introuvable après installation.".to_string()) }
        })?;
    }

    // 2b. Connexion Tailscale EN PREMIER : une clé invalide ou expirée échoue en quelques secondes,
    //     avant l'installation d'OpenSSH (qui peut durer près de 20 minutes sur certains postes).
    progress("Connexion au réseau sécurisé Arobase…");
    step(&format!("tailscale up --hostname={host} --accept-dns=false --accept-routes=false --unattended --login-server={} (clé masquée)", login_server.unwrap_or("(défaut)")), || {
        let ts = tailscale_exe();
        let ver = run(&ts, &["version"])?.1;
        let nums: Vec<u32> = ver.lines().next().unwrap_or("").split('.').take(2).filter_map(|x| x.trim().parse().ok()).collect();
        let by_file = nums.len() == 2 && (nums[0], nums[1]) >= (1, 80);
        let key_file = tmp_dir().join("k.tmp");
        let hn = format!("--hostname={host}");
        let auth = if by_file {
            fs::write(&key_file, key).map_err(|e| e.to_string())?;
            format!("--auth-key=file:{}", key_file.display())
        } else {
            warn("Tailscale < 1.80 : clé passée en argument (visible brièvement dans les processus).");
            format!("--auth-key={key}")
        };
        let mut args: Vec<String> = vec!["up".into(), hn.clone(), "--accept-dns=false".into(), "--accept-routes=false".into(), "--unattended".into(), "--reset".into(), auth.clone()];
        if let Some(ls) = login_server {
            // Headscale exige un client >= 1.80. Pas de --advertise-tags : la clé porte déjà l'étiquette.
            if !by_file { return Err("Le client Tailscale installé sur ce poste est trop ancien (version 1.80 minimum requise). Contactez le technicien.".into()); }
            args.push(format!("--login-server={ls}"));
        }
        let argv: Vec<&str> = args.iter().map(|s| s.as_str()).collect();
        let r = run(&ts, &argv);
        let _ = fs::remove_file(&key_file);
        let (code, out) = r?;
        if code != 0 { return Err(format!("tailscale up a échoué : {out}")); }
        for _ in 0..30 {
            if let Some(j) = ts_json() {
                if j["BackendState"] == "Running" {
                    let ip = j["Self"]["TailscaleIPs"].as_array().and_then(|a| a.iter().filter_map(|v| v.as_str()).find(|s| s.contains('.'))).map(String::from);
                    if let Some(ip) = ip {
                        st.ts_ip = ip;
                        st.ts_dns = j["Self"]["DNSName"].as_str().unwrap_or(host).trim_end_matches('.').to_string();
                        save_state(st);
                        return Ok(());
                    }
                }
            }
            std::thread::sleep(Duration::from_secs(2));
        }
        let diag = run(&ts, &["status"]).map(|(_, o)| o.lines().take(6).collect::<Vec<_>>().join(" | ")).unwrap_or_default();
        Err(format!("Tailscale ne s'est pas connecté (code expiré, déjà utilisé ou réseau bloqué ?). État : {diag}"))
    })?;

    // 3. OpenSSH Server
    progress("Installation du service de connexion sécurisée (téléchargement vérifié, quelques secondes ; plus long si Windows doit le fournir)…");
    let svc = ps("$s=Get-Service sshd -EA SilentlyContinue; if($s){\"$($s.StartType)|$($s.Status)\"}else{'absent'}")?;
    if svc == "absent" {
        st.installed_openssh = true;
        st.sshd_prev_start = "Disabled".into();
        save_state(st);
        let how = step("Installer OpenSSH Server (MSI Microsoft vérifié, sinon winget, sinon composant Windows)", || {
            ps(&crate::openssh::install_script(&tmp_dir().to_string_lossy()))
                .map(|o| o.lines().last().unwrap_or("").trim().to_string())
                .map_err(explain_openssh_failure)
        })?;
        st.openssh_how = how.clone();
        save_state(st);
        journal(&format!("OPENSSH installe par : {how} ; sshd : {}", sshd_exe().display()));
    } else {
        info("OpenSSH Server déjà présent : état d'origine restauré à la fin.");
        let (a, b) = svc.split_once('|').unwrap_or(("Manual", "Stopped"));
        st.sshd_prev_start = a.to_string();
        st.sshd_prev_running = b == "Running";
        save_state(st);
    }

    // 3b. Compte Entra ID : sshd ne sait pas le retrouver, on crée le compte local temporaire de support
    if st.temp_account {
        progress("Création du compte temporaire de support…");
        step(&format!("Créer le compte local temporaire '{}' (Administrateurs, mot de passe aléatoire inconnu, masqué de l'écran de connexion, supprimé à la fin)", tempuser::NAME), || tempuser::create())?;
        journal(&format!("COMPTE temporaire '{}' cree (compte Entra ID du client non utilisable par sshd) ; supprime a la fin de la session", tempuser::NAME));
    }

    // 4. Configuration SSH
    progress("Configuration de la sécurité…");
    step(&format!("Durcir sshd_config (clé publique seule, AllowUsers {user}, journaux INFO)"), || {
        fs::create_dir_all(ssh_dir()).map_err(|e| e.to_string())?;
        if !sshd_config().exists() || read(&sshd_config()).contains(crate::openssh::STUB_MARK) {
            let def = sshd_exe().with_file_name("sshd_config_default");
            if def.exists() { fs::copy(&def, sshd_config()).map_err(|e| e.to_string())?; } else { fs::write(sshd_config(), "").map_err(|e| e.to_string())?; }
        }
        fs::write(sshd_config(), sshcfg::set_block(&read(&sshd_config()), user, None, Some(&force_command()))).map_err(|e| e.to_string())
    })?;
    step("Poser la clé publique Arobase dans administrators_authorized_keys (SYSTEM + Administrateurs)", || {
        fs::create_dir_all(ssh_dir()).map_err(|e| e.to_string())?;
        fs::write(admin_keys(), sshcfg::add_key(&read(&admin_keys()), pubkey)).map_err(|e| e.to_string())?;
        lock_file(&admin_keys())
    })?;
    step("Pare-feu : port 22 UNIQUEMENT depuis 100.64.0.0/10 (règle ouverte d'origine désactivée)", || {
        let was = ps(&format!(
            "$d=Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -EA SilentlyContinue; $was=$false; \
             if($d){{ $was=($d.Enabled -eq 'True'); if($was){{ Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' }} }}; \
             $r=@(Get-NetFirewallRule -DisplayName '{FW_RULE}' -EA SilentlyContinue); if($r.Count){{ $r | Remove-NetFirewallRule }}; \
             New-NetFirewallRule -DisplayName '{FW_RULE}' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 -RemoteAddress '100.64.0.0/10' -Profile Any -Description 'Temporaire - support Arobase' | Out-Null; \
             Write-Output $was"))?;
        st.default_fw_was_enabled = was.eq_ignore_ascii_case("true");
        save_state(st);
        Ok(())
    })?;

    // 6. sshd : écoute sur l'adresse Tailscale uniquement, validation, démarrage
    step("Restreindre sshd à l'adresse Tailscale, valider la config (sshd -t), démarrer sshd", || {
        let ip = st.ts_ip.clone();
        fs::write(sshd_config(), sshcfg::set_block(&read(&sshd_config()), user, Some(&ip), Some(&force_command()))).map_err(|e| e.to_string())?;
        // Poste où OpenSSH n'a jamais démarré : pas encore de clés d'hôte, `sshd -t` échouerait (« no hostkeys available »).
        let has_hostkeys = fs::read_dir(ssh_dir()).map(|d| d.flatten().any(|e| {
            let n = e.file_name().to_string_lossy().to_string();
            n.starts_with("ssh_host_") && n.ends_with("_key")
        })).unwrap_or(false);
        if !has_hostkeys {
            let keygen = sshd_exe().with_file_name("ssh-keygen.exe");
            let (c, o) = run(&keygen, &["-A"])?;
            if c != 0 { return Err(format!("génération des clés d'hôte SSH impossible : {o}")); }
        }
        // Toujours (idempotent) : des clés créées par une version précédente peuvent avoir des droits trop larges.
        fix_hostkey_perms(&ssh_dir())?;
        let (c, o) = run(&sshd_exe(), &["-t"])?;
        if c != 0 { return Err(format!("sshd_config invalide : {o}")); }
        ps("Set-Service sshd -StartupType Manual; if((Get-Service sshd).Status -eq 'Running'){ Restart-Service sshd -Force } else { Start-Service sshd }; if((Get-Service sshd).Status -ne 'Running'){throw 'sshd ne démarre pas.'}").map(|_| ())?;
        info(&format!("sshd démarré : écoute {ip}:22, AllowUsers {user}."));
        journal(&format!("SSHD demarre : ecoute {ip}:22 ; AllowUsers {user} ; cle posee dans administrators_authorized_keys"));
        Ok(())
    })
}

// ---------------------------------------------------------------------------------------------
// NETTOYAGE (idempotent ; chaque étape isolée)
// ---------------------------------------------------------------------------------------------
fn attempt(label: &str, f: impl FnOnce() -> Result<(), String>) {
    if dry() { log("DRYRUN", &format!("[SIMULATION] {label}")); return; }
    match f() {
        Ok(()) => info(&format!("Nettoyage OK : {label}")),
        Err(e) => {
            error(&format!("Nettoyage ÉCHEC ({label}) : {e}"));
            journal(&format!("NETTOYAGE ECHEC ({label}) : {}", e.chars().take(300).collect::<String>()));
        }
    }
}

/// Comme `attempt`, avec nouvel essai (5 fois, 2 s) quand l'erreur est un partage de fichier (os error 32/33).
fn attempt_retry(label: &str, mut f: impl FnMut() -> Result<(), String>) {
    if dry() { log("DRYRUN", &format!("[SIMULATION] {label}")); return; }
    let mut res = f();
    for _ in 1..5 {
        match &res { Err(e) if is_sharing_error(e) => { std::thread::sleep(Duration::from_secs(2)); res = f(); } _ => break }
    }
    attempt(label, || res);
}

/// Restes d'une session précédente (tâche de secours, dossier bin, compte temporaire, règle de pare-feu, bloc sshd_config).
pub fn leftovers() -> Vec<String> {
    let mut v = Vec::new();
    if dry() { return v; }
    if bin_dir().exists() { v.push(format!("dossier {}", bin_dir().display())); }
    if read(&sshd_config()).contains(sshcfg::BEGIN) { v.push("bloc Escale dans sshd_config".into()); }
    let script = format!("$o=@(); if(Get-ScheduledTask -TaskName '{TASK}' -EA SilentlyContinue){{$o+='tâche planifiée {TASK}'}};         if(Get-NetFirewallRule -DisplayName '{FW_RULE}' -EA SilentlyContinue){{$o+='règle de pare-feu Escale'}};         $u=Get-LocalUser -Name '{}' -EA SilentlyContinue; if($u -and $u.Description -like '{}*'){{$o+='compte temporaire {}'}}; if(Test-Path -LiteralPath (Join-Path $env:SystemDrive 'Users\\{}')){{$o+='profil temporaire {}'}}; $o -join [char]10", tempuser::NAME, tempuser::MARK, tempuser::NAME, tempuser::NAME, tempuser::NAME);
    if let Ok(o) = ps(&script) { v.extend(o.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty())); }
    v
}

pub fn cleanup() {
    // Verrou simple entre processus (interface / tâche de secours)
    let lock = work_dir().join("cleanup.lock");
    if !dry() {
        for _ in 0..30 {
            if fs::OpenOptions::new().write(true).create_new(true).open(&lock).is_ok() { break; }
            if fs::metadata(&lock).and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).map(|e| e > Duration::from_secs(300)).unwrap_or(false) { let _ = fs::remove_file(&lock); }
            std::thread::sleep(Duration::from_secs(1));
        }
    }
    info("Nettoyage : début.");
    let st = load_state();

    // On ne touche à sshd que si la session est allée jusqu'à son étape (état d'origine enregistré) :
    // sinon (échec avant, p. ex. clé Tailscale invalide) on laisserait un sshd préexistant arrêté et désactivé.
    let sshd_touched = st.as_ref().map(|s| !s.sshd_prev_start.is_empty()).unwrap_or(false);
    if sshd_touched {
        attempt("arrêt de sshd", || ps("$s=Get-Service sshd -EA SilentlyContinue; if($s -and $s.Status -ne 'Stopped'){Stop-Service sshd -Force}").map(|_| ()));
    }
    attempt("retrait du bloc sshd_config", || {
        if sshd_config().exists() { fs::write(sshd_config(), sshcfg::remove_block(&read(&sshd_config()))).map_err(|e| e.to_string())?; }
        Ok(())
    });
    attempt("retrait de la clé publique", || {
        if admin_keys().exists() {
            let rest = sshcfg::remove_key(&read(&admin_keys()));
            if rest.trim().is_empty() { fs::remove_file(admin_keys()).map_err(|e| e.to_string())?; }
            else { fs::write(admin_keys(), rest).map_err(|e| e.to_string())?; lock_file(&admin_keys())?; }
        }
        Ok(())
    });
    // Après l'arrêt de sshd : le compte temporaire et son profil. Sans effet si le compte n'existe pas ou n'a pas été
    // créé par Escale (repère dans sa description).
    attempt_retry("suppression du compte temporaire de support", || { tempuser::remove()?; journal("COMPTE temporaire supprime (ou absent)"); Ok(()) });
    let reenable = st.as_ref().map(|s| s.default_fw_was_enabled).unwrap_or(false);
    attempt("suppression de la règle de pare-feu", || {
        let mut s = format!("$r=@(Get-NetFirewallRule -DisplayName '{FW_RULE}' -EA SilentlyContinue); if($r.Count){{ $r | Remove-NetFirewallRule }};");
        if reenable { s.push_str(" Enable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -EA SilentlyContinue;"); }
        ps(&s).map(|_| ())
    });
    if let Some(s) = st.as_ref().filter(|_| sshd_touched) {
        let prev = match s.sshd_prev_start.as_str() { "Automatic" | "Manual" | "Disabled" => s.sshd_prev_start.clone(), _ => "Disabled".into() };
        let running = s.sshd_prev_running;
        attempt("état d'origine de sshd", || {
            ps(&format!("if(Get-Service sshd -EA SilentlyContinue){{ Set-Service sshd -StartupType {prev}; {} }}", if running { "Start-Service sshd" } else { "" })).map(|_| ())
        });
    }
    let ours = st.as_ref().map(|s| !s.ts_hostname.is_empty()).unwrap_or(false)
        || ts_json().and_then(|j| j["Self"]["HostName"].as_str().map(|h| h.starts_with("support-"))).unwrap_or(false);
    if ours {
        attempt("tailscale logout (suppression du nœud éphémère)", || {
            if tailscale_exe().exists() { let _ = run(&tailscale_exe(), &["logout"])?; }
            Ok(())
        });
    }
    if st.as_ref().map(|s| s.installed_tailscale).unwrap_or(false) {
        attempt("désinstallation de Tailscale (installé par Escale)", || {
            ps(r#"$e = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA SilentlyContinue | Where-Object { $_.DisplayName -eq 'Tailscale' } | Select-Object -First 1
if($e -and $e.PSChildName -match '^\{'){ Start-Process msiexec.exe -ArgumentList "/x $($e.PSChildName) /qn /norestart" -Wait }
elseif($e -and $e.UninstallString){ Start-Process cmd.exe -ArgumentList "/c $($e.UninstallString) /quiet" -Wait }"#).map(|_| ())
        });
    }
    if let Some(names) = st.as_ref().map(|s| s.svc_reenabled.clone()).filter(|n| !n.is_empty()) {
        attempt("remise des services Windows dans leur état d'origine (désactivés)", || {
            for n in names.iter().filter(|n| matches!(n.as_str(), "Dnscache" | "iphlpsvc" | "netprofm" | "WinHttpAutoProxySvc")) {
                ps(&format!("Stop-Service -Name {n} -Force -EA SilentlyContinue; Set-Service -Name {n} -StartupType Disabled"))?;
            }
            journal(&format!("SERVICES remis dans leur etat d'origine (desactives) : {}", names.join(", ")));
            Ok(())
        });
    }
    if st.as_ref().map(|s| s.installed_openssh).unwrap_or(false) {
        attempt("désinstallation d'OpenSSH Server (installé par Escale)", || {
            let how = st.as_ref().map(|s| s.openssh_how.clone()).unwrap_or_default();
            ps(&crate::openssh::uninstall_script(&how)).map(|_| ())?;
            remove_dir_retry(&ssh_dir())
        });
    }
    attempt_retry("suppression des fichiers temporaires", || { remove_dir_retry(&tmp_dir())?; remove_dir_retry(&tools_dir())?; let _ = fs::remove_file(activity_log()); Ok(()) });
    attempt("suppression de l'état de session", || { let _ = fs::remove_file(state_file()); Ok(()) });
    attempt("suppression de la copie de secours de l'exe", || {
        let running_from_bin = std::env::current_exe().map(|p| p.starts_with(bin_dir())).unwrap_or(false);
        if running_from_bin {
            // On ne peut pas effacer l'exe en cours d'exécution : suppression différée.
            let cmd = format!("ping -n 5 127.0.0.1 >nul & rmdir /s /q \"{}\"", bin_dir().display());
            Command::new("cmd.exe").args(["/c", &cmd]).creation_flags(0x0800_0000).spawn().map_err(|e| e.to_string())?;
        } else { let _ = fs::remove_dir_all(bin_dir()); }
        Ok(())
    });
    info("Nettoyage : terminé. (Le journal session.log est conservé.)");
    journal("TERMINEE - acces supprime, poste nettoye");
    crate::report::end_report();
    if !dry() { let _ = fs::remove_file(&lock); }
    // Dernière étape : si le nettoyage tourne DANS la tâche, la supprimer l'interrompt (tout le reste est déjà fait).
    attempt("suppression de la tâche planifiée de secours", || ps(&format!("if(Get-ScheduledTask -TaskName '{TASK}' -EA SilentlyContinue){{ Unregister-ScheduledTask -TaskName '{TASK}' -Confirm:$false }}")).map(|_| ()));
}

#[cfg(test)]
mod openssh_msg_tests {
    use super::explain_openssh_failure;
    #[test]
    fn message_clair_sur_sources_introuvables() {
        let m = explain_openssh_failure("Add-WindowsCapability : Les fichiers sources sont introuvables.".into());
        assert!(m.contains("OpenSSH Server") && m.contains("winget"));
        assert_eq!(explain_openssh_failure("autre erreur".into()), "autre erreur");
    }
}
