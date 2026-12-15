//! Utilitaires : chemins, journal (sans secret), exécution PowerShell, mode simulation.
use std::{
    env, fs,
    io::Write,
    os::windows::process::CommandExt,
    path::PathBuf,
    process::Command,
    sync::atomic::{AtomicBool, Ordering},
};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;
static DRY: AtomicBool = AtomicBool::new(false);

pub fn set_dry(v: bool) { DRY.store(v, Ordering::Relaxed) }
pub fn dry() -> bool { DRY.load(Ordering::Relaxed) }

pub fn program_data() -> PathBuf { PathBuf::from(env::var("ProgramData").unwrap_or_else(|_| "C:\\ProgramData".into())) }
pub fn work_dir() -> PathBuf { program_data().join("Escale") }
pub fn log_file() -> PathBuf { work_dir().join("session.log") }
pub fn activity_log() -> PathBuf { work_dir().join("activite-technicien.log") }
pub fn state_file() -> PathBuf { work_dir().join("state.json") }
pub fn tmp_dir() -> PathBuf { work_dir().join("tmp") }
pub fn bin_dir() -> PathBuf { work_dir().join("bin") }
pub fn tools_dir() -> PathBuf { work_dir().join("tools") }
pub fn ssh_dir() -> PathBuf { program_data().join("ssh") }
pub fn sshd_config() -> PathBuf { ssh_dir().join("sshd_config") }
pub fn admin_keys() -> PathBuf { ssh_dir().join("administrators_authorized_keys") }
pub fn tailscale_exe() -> PathBuf {
    PathBuf::from(env::var("ProgramFiles").unwrap_or_else(|_| "C:\\Program Files".into())).join("Tailscale").join("tailscale.exe")
}
/// Emplacement d'origine de sshd.exe (composant Windows).
pub fn default_sshd_exe() -> PathBuf {
    PathBuf::from(env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into())).join("System32").join("OpenSSH").join("sshd.exe")
}
/// sshd.exe réel : celui du service `sshd` installé (composant Windows, MSI Microsoft…), sinon l'emplacement d'origine.
pub fn sshd_exe() -> PathBuf {
    let root = env::var("SystemRoot").unwrap_or_else(|_| "C:\\Windows".into());
    let out = Command::new("reg.exe").args(["query", r"HKLM\SYSTEM\CurrentControlSet\Services\sshd", "/v", "ImagePath"]).creation_flags(CREATE_NO_WINDOW).output();
    out.ok()
        .and_then(|o| crate::openssh::parse_image_path(&String::from_utf8_lossy(&o.stdout), &root))
        .filter(|p| p.exists())
        .unwrap_or_else(default_sshd_exe)
}

/// Masque tout secret avant écriture : clés de pré-autorisation (hskey-…, tskey-…) et blocs de clé privée.
pub fn mask(s: &str) -> String {
    if s.contains("PRIVATE KEY") { return "[CLE PRIVEE MASQUEE]".into(); }
    let mut cur = s.to_string();
    for pre in ["tskey-", "hskey-"] {
        let mut out = String::with_capacity(cur.len());
        let mut rest = cur.as_str();
        while let Some(i) = rest.find(pre) {
            out.push_str(&rest[..i]);
            out.push_str(pre);
            out.push_str("***");
            let after = &rest[i + pre.len()..];
            let end = after.find(|c: char| !(c.is_ascii_alphanumeric() || c == '-' || c == '_')).unwrap_or(after.len());
            rest = &after[end..];
        }
        out.push_str(rest);
        cur = out;
    }
    cur
}

pub fn log(level: &str, msg: &str) {
    let line = format!("{} [{}] {}", chrono::Local::now().format("%Y-%m-%d %H:%M:%S"), level, mask(msg));
    println!("{line}");
    if dry() { return; } // simulation : jamais d'écriture sur disque
    if fs::create_dir_all(work_dir()).is_ok() {
        if let Ok(mut f) = open_text_log(log_file()) {
            let _ = writeln!(f, "{line}");
        }
    }
}
/// Ouvre un journal lisible en ajout ; s'il est vide, y écrit la marque UTF-8 (BOM) pour que PowerShell 5.1 et le
/// Bloc-notes affichent correctement les accents. Les journaux déjà commencés sans marque restent inchangés.
pub fn open_text_log(path: impl AsRef<std::path::Path>) -> std::io::Result<fs::File> {
    let mut f = fs::OpenOptions::new().create(true).append(true).open(path)?;
    if f.metadata().map(|m| m.len() == 0).unwrap_or(false) { let _ = f.write_all(&[0xEF, 0xBB, 0xBF]); }
    Ok(f)
}
/// Historique lisible a la racine, comme C:\fixit-log.txt : C:\escale-log.txt.
pub fn journal(msg: &str) {
    if dry() { return; }
    let drive = env::var("SystemDrive").unwrap_or_else(|_| "C:".into());
    let who = format!("{}\\{}@{}", env::var("USERDOMAIN").unwrap_or_default(), env::var("USERNAME").unwrap_or_default(), env::var("COMPUTERNAME").unwrap_or_default());
    let ts = chrono::Local::now().format("%Y-%m-%d %H:%M:%S");
    if let Ok(mut f) = fs::OpenOptions::new().create(true).append(true).open(format!("{drive}\\escale-log.txt")) {
        let _ = writeln!(f, "{ts} | {who} | escale | SESSION | {}", mask(msg));
    }
}

pub fn info(m: &str) { log("INFO", m) }
pub fn warn(m: &str) { log("WARN", m) }
pub fn error(m: &str) { log("ERREUR", m) }

/// Exécute (ou décrit en simulation) une étape.
pub fn step<T: Default>(desc: &str, f: impl FnOnce() -> Result<T, String>) -> Result<T, String> {
    if dry() { log("DRYRUN", &format!("[SIMULATION] {desc}")); return Ok(T::default()); }
    info(desc);
    f()
}

fn b64(data: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut o = String::new();
    for c in data.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        o.push(T[(n >> 18) as usize & 63] as char);
        o.push(T[(n >> 12) as usize & 63] as char);
        o.push(if c.len() > 1 { T[(n >> 6) as usize & 63] as char } else { '=' });
        o.push(if c.len() > 2 { T[n as usize & 63] as char } else { '=' });
    }
    o
}

/// Lance un script PowerShell (encodé, donc sans souci de guillemets). Renvoie stdout.
pub fn ps(script: &str) -> Result<String, String> {
    let full = format!(
        "[Console]::OutputEncoding=[Text.Encoding]::UTF8; $ErrorActionPreference='Stop'; $ProgressPreference='SilentlyContinue'; {script}"
    );
    let utf16: Vec<u8> = full.encode_utf16().flat_map(|u| u.to_le_bytes()).collect();
    let out = Command::new("powershell.exe")
        .args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", &b64(&utf16)])
        .creation_flags(CREATE_NO_WINDOW)
        .output()
        .map_err(|e| format!("PowerShell introuvable : {e}"))?;
    let so = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if out.status.success() { Ok(so) } else {
        Err(mask(&clean_clixml(&format!("{} {}", String::from_utf8_lossy(&out.stderr).trim(), so).trim().to_string())))
    }
}

/// Erreur de partage Windows (fichier utilisé par un autre processus : os error 32/33) : on peut réessayer.
pub fn is_sharing_error(e: &str) -> bool {
    e.contains("os error 32") || e.contains("os error 33") || e.contains("utilisé par un autre processus") || e.contains("being used by another process") || e.contains("encore utilisés")
}
/// Supprime un dossier en réessayant (5 fois, 2 s) sur les erreurs de partage ; l'erreur finale indique l'opération et le chemin.
pub fn remove_dir_retry(p: &std::path::Path) -> Result<(), String> {
    if !p.exists() { return Ok(()); }
    let mut last = String::new();
    for i in 0..5 {
        match fs::remove_dir_all(p) {
            Ok(()) => return Ok(()),
            Err(e) => { last = e.to_string(); if !is_sharing_error(&last) || i == 4 { break; } std::thread::sleep(std::time::Duration::from_secs(2)); }
        }
    }
    Err(format!("suppression du dossier {} impossible : {last}", p.display()))
}

/// Lance un exécutable (sans fenêtre). Renvoie (code, sortie).
pub fn run(exe: &PathBuf, args: &[&str]) -> Result<(i32, String), String> {
    let out = Command::new(exe).args(args).creation_flags(CREATE_NO_WINDOW).output().map_err(|e| format!("{} : {e}", exe.display()))?;
    let txt = format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr));
    Ok((out.status.code().unwrap_or(-1), mask(txt.trim())))
}

/// Verrouille un dossier : SYSTEM + Administrateurs uniquement (SID, indépendant de la langue).
pub fn lock_dir(p: &PathBuf) -> Result<(), String> {
    let (c, o) = run(&PathBuf::from("icacls.exe"), &[&p.to_string_lossy(), "/inheritance:r", "/grant:r", "*S-1-5-18:(OI)(CI)F", "*S-1-5-32-544:(OI)(CI)F"])?;
    if c == 0 { Ok(()) } else { Err(format!("icacls : {o}")) }
}
/// Clés d'hôte privées créées par `ssh-keygen -A` : sshd refuse de démarrer si une autre entrée que SYSTEM et
/// Administrateurs figure dans leurs droits (ssh-keygen ajoute l'utilisateur courant). On repart des droits hérités,
/// on met Administrateurs propriétaire, puis on ne laisse que SYSTEM et Administrateurs.
pub fn fix_hostkey_perms(dir: &PathBuf) -> Result<(), String> {
    for e in std::fs::read_dir(dir).map_err(|e| e.to_string())?.flatten() {
        let n = e.file_name().to_string_lossy().to_string();
        if n.starts_with("ssh_host_") && n.ends_with("_key") {
            let p = e.path().to_string_lossy().to_string();
            let _ = run(&PathBuf::from("icacls.exe"), &[&p, "/reset"])?;
            let _ = run(&PathBuf::from("icacls.exe"), &[&p, "/setowner", "*S-1-5-32-544"])?;
            lock_file(&e.path())?;
        }
    }
    Ok(())
}

/// Rend lisible une erreur PowerShell sérialisée en CLIXML (« #< CLIXML <Objs…> »).
pub fn clean_clixml(s: &str) -> String {
    if !s.contains("#< CLIXML") { return s.to_string(); }
    let mut out = String::new();
    let mut rest = s;
    while let Some(i) = rest.find("<S S=\"Error\">") {
        rest = &rest[i + 13..];
        let end = rest.find("</S>").unwrap_or(rest.len());
        out.push_str(&rest[..end]);
        rest = &rest[end..];
    }
    let t = out
        .replace("_x000D__x000A_", " ").replace("_x000D_", "").replace("_x000A_", " ")
        .replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&").replace("&quot;", "\"").replace("&apos;", "'");
    let t = t.split_whitespace().collect::<Vec<_>>().join(" ");
    // on garde la première phrase utile (le reste n'est que la position dans le script)
    let t = t.split(" Au caractère").next().unwrap_or(&t).split(" At line:").next().unwrap_or(&t).trim().to_string();
    if t.is_empty() { s.to_string() } else { t }
}

pub fn lock_file(p: &PathBuf) -> Result<(), String> {
    let (c, o) = run(&PathBuf::from("icacls.exe"), &[&p.to_string_lossy(), "/inheritance:r", "/grant:r", "*S-1-5-18:F", "*S-1-5-32-544:F"])?;
    if c == 0 { Ok(()) } else { Err(format!("icacls : {o}")) }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn erreurs_de_partage() { assert!(is_sharing_error("x (os error 32)")); assert!(!is_sharing_error("os error 5")); }
    #[test]
    fn nettoie_le_clixml() {
        let s = "#< CLIXML\n<Objs Version=\"1.1.0.1\"><S S=\"Error\">Start-Service : Impossible de démarrer le service._x000D__x000A_</S><S S=\"Error\">Au caractère Ligne:1 : 241_x000D__x000A_</S></Objs>";
        assert_eq!(clean_clixml(s), "Start-Service : Impossible de démarrer le service.");
        assert_eq!(clean_clixml("erreur simple"), "erreur simple");
    }
    #[test]
    fn masque_les_cles_tailscale() {
        let m = mask("up --auth-key=tskey-auth-kABC123-XYZ789 fin");
        assert!(!m.contains("XYZ789") && m.contains("tskey-***") && m.ends_with(" fin"));
        let h = mask("up --auth-key=hskey-auth-AbC-0123456789abcdef fin");
        assert!(!h.contains("0123456789") && h.contains("hskey-***") && h.ends_with(" fin"));
    }
    #[test]
    fn masque_les_cles_privees() {
        assert_eq!(mask("-----BEGIN OPENSSH PRIVATE KEY-----\nAAA"), "[CLE PRIVEE MASQUEE]");
    }
    #[test]
    fn base64_correct() {
        assert_eq!(b64(b"Man"), "TWFu");
        assert_eq!(b64(b"Ma"), "TWE=");
        assert_eq!(b64(b"M"), "TQ==");
    }
}

#[cfg(test)]
mod bom_tests {
    #[test]
    fn marque_utf8_une_seule_fois() {
        let p = std::env::temp_dir().join(format!("escale-bom-{}.txt", std::process::id()));
        let _ = std::fs::remove_file(&p);
        { use std::io::Write; let mut f = super::open_text_log(&p).unwrap(); writeln!(f, "é").unwrap(); }
        { use std::io::Write; let mut f = super::open_text_log(&p).unwrap(); writeln!(f, "è").unwrap(); }
        let b = std::fs::read(&p).unwrap(); let _ = std::fs::remove_file(&p);
        assert_eq!(&b[..3], b"\xEF\xBB\xBF");
        assert_eq!(b.windows(3).filter(|w| *w == b"\xEF\xBB\xBF").count(), 1);
    }
}
