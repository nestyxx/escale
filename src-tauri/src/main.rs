#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! Escale : petite fenêtre fixe (nom + code à donner au technicien) ; --cleanup / --dry-run en ligne de commande.
mod account;
mod credentials;
mod diag;
mod openssh;
mod report;
mod session;
mod tempuser;
mod sshcfg;
mod util;
mod wrapper;

use serde::Serialize;
use session::{Config, DEFAULT_MAX};
use std::sync::{Arc, Mutex};
use tauri::{Emitter, Manager, State as TState, WindowEvent};

extern "system" { fn AttachConsole(pid: u32) -> i32; }

struct Shared {
    cfg: Config,
    broker: String,
    active: Mutex<Option<session::State>>,
}
type Sh = Arc<Shared>;

#[derive(Serialize)]
struct Info { name: String, ip: String, ends_at_ms: i64, code: String, notice: String }

fn emit(app: &tauri::AppHandle, ev: &str, msg: &str) { let _ = app.emit(ev, msg.to_string()); }

#[tauri::command]
async fn start_session(app: tauri::AppHandle, sh: TState<'_, Sh>, code: String) -> Result<Info, String> {
    let shared = sh.inner().clone();
    let app2 = app.clone();
    let st = tauri::async_runtime::spawn_blocking(move || {
        report::set_target(&shared.broker, code.trim());
        let c = credentials::get_session_credentials(&shared.cfg, &shared.broker, &code)?;
        session::start(&c.cfg, &c.auth_key, &|m| emit(&app2, "progress", m))
    }).await.map_err(|e| e.to_string())??;
    let short = st.ts_hostname.strip_prefix("escale-").unwrap_or("").to_string();
    let notice = if st.temp_account {
        "Votre compte Microsoft Entra ID ne permet pas la connexion SSH sous Windows. Escale a créé un compte local temporaire « escale-support » pour le technicien ; il est supprimé à la fin de la session.".to_string()
    } else { String::new() };
    let av = report::note_antivirus();
    let notice = match av { Some(a) if notice.is_empty() => a, Some(a) => format!("{notice}
{a}"), None => notice };
    if !notice.is_empty() { util::warn(&notice); util::journal(&format!("AVERTISSEMENT : {notice}")); }
    let info = Info { name: st.ts_dns.clone(), ip: st.ts_ip.clone(), ends_at_ms: st.expires_ms, code: short, notice };
    *sh.active.lock().unwrap() = Some(st);
    // Surveillance : expiration, ou nettoyage fait par la tâche de secours
    let shared = sh.inner().clone();
    let mut watcher = diag::Watcher::new();
    let mut tick = 0u32;
    std::thread::spawn(move || loop {
        std::thread::sleep(std::time::Duration::from_secs(2));
        tick += 1;
        if tick % 6 == 0 { for why in watcher.poll() { emit(&app, "warning", &format!("Le technicien ne parvient pas à se connecter : {why}")); } }
        let ends = match shared.active.lock().unwrap().as_ref() { Some(s) => s.expires_ms, None => return };
        if session::now_ms() >= ends {
            end(&shared, &app, "La durée maximale est atteinte. La session est terminée et votre poste est nettoyé.");
            return;
        }
        if !util::state_file().exists() {
            *shared.active.lock().unwrap() = None;
            emit(&app, "ended", "La session est terminée.");
            return;
        }
    });
    Ok(info)
}

fn end(sh: &Sh, app: &tauri::AppHandle, msg: &str) {
    if sh.active.lock().unwrap().take().is_some() { session::cleanup(); }
    emit(app, "ended", msg);
}

#[tauri::command]
async fn end_session(app: tauri::AppHandle, sh: TState<'_, Sh>) -> Result<(), String> {
    let shared = sh.inner().clone();
    tauri::async_runtime::spawn_blocking(move || end(&shared, &app, "La session est terminée. Votre poste a été nettoyé. Merci !"))
        .await.map_err(|e| e.to_string())
}

#[tauri::command]
fn quit(app: tauri::AppHandle) { app.exit(0); }

/// Journal d'activité du technicien (écrit par l'enveloppe SSH) : lignes JSON à partir d'un décalage en octets.
#[derive(Serialize)]
struct Activity { next: u64, lines: Vec<String> }

#[tauri::command]
fn activity(from: Option<u64>) -> Activity {
    use std::io::{Read, Seek, SeekFrom};
    let Ok(mut f) = std::fs::File::open(util::activity_log()) else { return Activity { next: 0, lines: vec![] } };
    let len = f.metadata().map(|m| m.len()).unwrap_or(0);
    let from = match from { Some(o) if o <= len => o, Some(_) => 0, None => len }; // None : « à partir de maintenant »
    let _ = f.seek(SeekFrom::Start(from));
    let mut buf = Vec::new();
    let _ = f.take(256 * 1024).read_to_end(&mut buf);
    // ne rendre que des lignes complètes
    let end = buf.iter().rposition(|b| *b == b'\n').map(|i| i + 1).unwrap_or(0);
    let text = String::from_utf8_lossy(&buf[..end]).to_string();
    Activity { next: from + end as u64, lines: text.lines().filter(|l| !l.trim().is_empty()).map(|l| l.to_string()).collect() }
}

#[tauri::command]
fn resize_window(app: tauri::AppHandle, width: f64, height: f64) {
    if let Some(w) = app.get_webview_window("main") { let _ = w.set_size(tauri::LogicalSize::new(width, height)); let _ = w.center(); }
}

#[derive(Serialize)]
struct AppInfo { version: String }

#[tauri::command]
fn app_info(app: tauri::AppHandle) -> AppInfo { AppInfo { version: app.package_info().version.to_string() } }

/// Ouvre la page du projet (adresse fixe, rien n'est passé à un interpréteur de commandes).
#[tauri::command]
fn open_repo() {
    use std::os::windows::process::CommandExt;
    let _ = std::process::Command::new("rundll32.exe").args(["url.dll,FileProtocolHandler", "https://github.com/nestyxx/escale"]).creation_flags(0x0800_0000).spawn();
}

fn arg_value(args: &[String], name: &str) -> Option<String> {
    args.iter().position(|a| a == name).and_then(|i| args.get(i + 1)).cloned()
}

/// Le dossier de données de WebView2 doit être inscriptible. Sinon (profil protégé, élévation par un autre compte,
/// redirection, antivirus) Edge refuse de démarrer : on bascule alors sur un dossier de %ProgramData%\Escale.
fn writable_dir(d: &std::path::Path) -> bool {
    if std::fs::create_dir_all(d).is_err() { return false; }
    let t = d.join(".escale-test");
    let ok = std::fs::write(&t, b"x").is_ok();
    let _ = std::fs::remove_file(&t);
    ok
}
fn prepare_webview_dir() {
    if std::env::var_os("WEBVIEW2_USER_DATA_FOLDER").is_some() { return; }
    let default = std::env::var_os("LOCALAPPDATA").map(|b| std::path::PathBuf::from(b).join("io.github.nestyxx.escale").join("EBWebView"));
    if default.as_deref().map(writable_dir).unwrap_or(false) { return; }
    for alt in [util::program_data().join("Escale").join("webview"), std::env::temp_dir().join("Escale-webview")] {
        if writable_dir(&alt) {
            unsafe { std::env::set_var("WEBVIEW2_USER_DATA_FOLDER", &alt); }
            util::journal(&format!("WebView2 : dossier de donnees par defaut inutilisable, repli sur {}", alt.display()));
            return;
        }
    }
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let has = |f: &str| args.iter().any(|a| a == f);
    if has("--ssh-wrapper") { std::process::exit(wrapper::run()); } // ForceCommand de sshd : journalise puis exécute la commande du technicien
    let cli = has("--cleanup") || has("--dry-run") || has("--help") || has("--headless") || has("--test-openssh");
    if cli { unsafe { AttachConsole(u32::MAX); } } // affiche dans la console parente
    if has("--help") {
        println!("Escale.exe [--dry-run] [--cleanup] [--max-minutes N] [--pubkey-file F] [--allow-user U] [--host NOM] [--headless --auth-key-file F] [--test-openssh] [--broker-url U] [--login-server U (mode direct)] [--auth-key CODE (avec --dry-run)]");
        return;
    }
    util::set_dry(has("--dry-run"));
    if has("--test-openssh") { openssh::self_test(); return; }

    let pubkey = match arg_value(&args, "--pubkey-file") {
        Some(f) => std::fs::read_to_string(&f).unwrap_or_else(|e| { eprintln!("{f} : {e}"); String::new() }),
        None => env!("ESCALE_PUBKEY").to_string(),
    };
    let cfg = Config {
        pubkey,
        max_minutes: arg_value(&args, "--max-minutes").and_then(|v| v.parse().ok()).unwrap_or(DEFAULT_MAX),
        allow_user: arg_value(&args, "--allow-user"),
        host: arg_value(&args, "--host"),
        login_server: arg_value(&args, "--login-server").and_then(|u| sshcfg::valid_login_server(&u).ok()),
    };

    let broker = arg_value(&args, "--broker-url").unwrap_or_else(|| env!("ESCALE_BROKER_URL").to_string());
    if has("--cleanup") { util::info("Nettoyage demandé (--cleanup)."); session::cleanup(); return; }
    if has("--dry-run") {
        let key = arg_value(&args, "--auth-key").unwrap_or_default();
        // Simulation : un code à 6 chiffres n'est JAMAIS échangé (le broker le consommerait).
        let c = if credentials::provider_for(&key) == Ok(credentials::Provider::Broker) {
            util::log("DRYRUN", "[SIMULATION] Échanger le code à 6 chiffres auprès du broker (clé Headscale + serveur + clé publique SSH + durée)");
            credentials::Credentials { auth_key: String::new(), cfg: session::Config { pubkey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIsimulationsimulation".into(), max_minutes: cfg.max_minutes, allow_user: cfg.allow_user.clone(), host: None, login_server: cfg.login_server.clone() } }
        } else {
            match credentials::get_session_credentials(&cfg, &broker, &key) { Ok(c) => c, Err(e) => { eprintln!("ERREUR : {e}"); return; } }
        };
        match session::start(&c.cfg, &c.auth_key, &|m| println!("… {m}")) {
            Ok(_) => { session::cleanup(); }
            Err(e) => eprintln!("ERREUR : {e}"),
        }
        return;
    }

    if has("--headless") {
        // Mode sans fenêtre (tests, automatisation) : démarre la session, attend l'expiration ou la fin, nettoie.
        let code = match arg_value(&args, "--auth-key-file") {
            Some(f) => { let k = std::fs::read_to_string(&f).unwrap_or_default(); let _ = std::fs::remove_file(&f); k } // fichier lu puis supprimé
            None => arg_value(&args, "--auth-key").unwrap_or_default(),
        };
        let c = match credentials::get_session_credentials(&cfg, &broker, &code) { Ok(c) => c, Err(e) => { util::error(&e); return; } };
        match session::start(&c.cfg, &c.auth_key, &|m| util::info(m)) {
            Ok(st) => {
                util::info(&format!("HEADLESS : session active sur {} ({}).", st.ts_dns, st.ts_ip));
                while session::now_ms() < st.expires_ms && util::state_file().exists() { std::thread::sleep(std::time::Duration::from_secs(2)); }
                if util::state_file().exists() { session::cleanup(); }
            }
            Err(e) => util::error(&format!("HEADLESS : échec : {e}")),
        }
        return;
    }
    prepare_webview_dir();
    let shared: Sh = Arc::new(Shared { cfg, broker, active: Mutex::new(None) });
    tauri::Builder::default()
        .manage(shared)
        .invoke_handler(tauri::generate_handler![start_session, end_session, quit, app_info, open_repo, activity, resize_window])
        .on_window_event(|w, ev| {
            if let WindowEvent::CloseRequested { api, .. } = ev {
                let sh: Sh = w.state::<Sh>().inner().clone();
                let active = sh.active.lock().unwrap().is_some();
                if active {
                    // Fermer la fenêtre met fin à la session : nettoyage puis sortie.
                    api.prevent_close();
                    let app = w.app_handle().clone();
                    std::thread::spawn(move || { end(&sh, &app, ""); app.exit(0); });
                }
            }
        })
        .run(tauri::generate_context!())
        .expect("erreur au lancement d'Escale");
}

#[cfg(test)]
mod webview_tests {
    #[test]
    fn dossier_inscriptible_ou_non() {
        let base = std::env::temp_dir().join(format!("escale-wv-{}", std::process::id()));
        assert!(super::writable_dir(&base.join("a")));
        // un « dossier » placé sous un fichier ordinaire ne peut pas être créé
        let f = base.join("fichier"); std::fs::write(&f, b"x").unwrap();
        assert!(!super::writable_dir(&f.join("b")));
        let _ = std::fs::remove_dir_all(&base);
    }
}
