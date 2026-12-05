//! Enveloppe SSH (`Escale.exe --ssh-wrapper`, appelée par `ForceCommand` de sshd) : journalise chaque commande du
//! technicien et son résultat, puis l'exécute.
//!  - flux affiché en direct dans la fenêtre : `C:\ProgramData\Escale\activite-technicien.log` (JSON, une ligne par évènement) ;
//!  - historique lisible conservé après la session : `C:\escale-log.txt` (comme `C:\fixit-log.txt`).
//! C'est l'exécutable signé qui fait ce travail (un script PowerShell équivalent était supprimé par Kaspersky).
use crate::util;
use std::{
    env,
    fs::OpenOptions,
    io::{Read, Write},
    os::windows::process::CommandExt,
    process::{Command, Stdio},
};

const NO_WINDOW: u32 = 0x0800_0000;
extern "system" {
    fn MultiByteToWideChar(cp: u32, flags: u32, src: *const u8, n: i32, dst: *mut u16, m: i32) -> i32;
}

/// Page de codes OEM (celle des programmes console) -> texte.
fn oem_to_string(b: &[u8]) -> String {
    if b.is_empty() { return String::new(); }
    unsafe {
        let n = MultiByteToWideChar(1, 0, b.as_ptr(), b.len() as i32, std::ptr::null_mut(), 0);
        if n <= 0 { return String::from_utf8_lossy(b).to_string(); }
        let mut w = vec![0u16; n as usize];
        MultiByteToWideChar(1, 0, b.as_ptr(), b.len() as i32, w.as_mut_ptr(), n);
        String::from_utf16_lossy(&w)
    }
}

fn b64_decode(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in s.bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' => 62,
            b'/' => 63,
            b'=' => break,
            _ => return None,
        } as u32;
        acc = (acc << 6) | v;
        bits += 6;
        if bits >= 8 { bits -= 8; out.push((acc >> bits) as u8); acc &= (1 << bits) - 1; }
    }
    Some(out)
}

/// Texte lisible d'une commande : décode `-EncodedCommand <base64 UTF-16LE>` de PowerShell, sinon la commande telle quelle.
const SILENCE: &str = "$ProgressPreference = 'SilentlyContinue'; ";

pub fn readable(cmd: &str) -> String {
    let r = readable_raw(cmd);
    r.strip_prefix(SILENCE).unwrap_or(&r).trim().to_string()
}

fn readable_raw(cmd: &str) -> String {
    let toks: Vec<&str> = cmd.split_whitespace().collect();
    for (i, t) in toks.iter().enumerate() {
        let l = t.to_ascii_lowercase();
        if matches!(l.as_str(), "-e" | "-ec" | "-enc" | "-encodedcommand") {
            if let Some(raw) = toks.get(i + 1).and_then(|b| b64_decode(b)) {
                let u: Vec<u16> = raw.chunks_exact(2).map(|p| u16::from_le_bytes([p[0], p[1]])).collect();
                return String::from_utf16_lossy(&u).trim().to_string();
            }
        }
    }
    cmd.trim().to_string()
}

fn is_transfer(cmd: &str) -> bool {
    let first = cmd.trim_start().trim_start_matches('"');
    let first = first.split(|c: char| c.is_whitespace() || c == '"').next().unwrap_or("").to_ascii_lowercase();
    let name = first.rsplit(|c| c == '\\' || c == '/').next().unwrap_or("");
    matches!(name, "scp" | "scp.exe" | "sftp-server" | "sftp-server.exe")
}

struct Logger { feed: String, hist: String, who: String }
impl Logger {
    fn new() -> Self {
        let drive = env::var("SystemDrive").unwrap_or_else(|_| "C:".into());
        Logger {
            feed: env::var("ESCALE_ACTIVITY_LOG").unwrap_or_else(|_| util::activity_log().display().to_string()),
            hist: env::var("ESCALE_ROOT_LOG").unwrap_or_else(|_| format!("{drive}\\escale-log.txt")),
            who: format!("{}\\{}@{}", env::var("USERDOMAIN").unwrap_or_default(), env::var("USERNAME").unwrap_or_default(), env::var("COMPUTERNAME").unwrap_or_default()),
        }
    }
    fn w(&self, kind: &str, text: &str) {
        let mut t: String = text.chars().take(3000).collect();
        if text.chars().count() > 3000 { t.push_str("\n[… tronqué]"); }
        let t = util::mask(&t);
        let now = chrono::Local::now();
        let j = serde_json::json!({ "t": now.format("%H:%M:%S").to_string(), "k": kind, "x": t });
        if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(&self.feed) { let _ = writeln!(f, "{j}"); }
        let label = match kind { "cmd" => "COMMANDE", "out" => "RESULTAT", "end" => "FIN", "xfer" => "TRANSFERT", _ => "SHELL" };
        if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(&self.hist) {
            let ts = now.format("%Y-%m-%d %H:%M:%S");
            let mut s = String::new();
            for l in t.lines().filter(|l| !l.trim().is_empty()) { s.push_str(&format!("{ts} | {} | escale | {label} | {l}\r\n", self.who)); }
            let _ = f.write_all(s.as_bytes());
        }
    }
}

fn shell_command(cmd: &str) -> Command {
    let mut c = Command::new("cmd.exe");
    c.raw_arg(format!("/d /s /c \"{cmd}\"")).creation_flags(NO_WINDOW);
    c
}

/// Point d'entrée : renvoie le code de sortie de la commande exécutée.
pub fn run() -> i32 {
    let log = Logger::new();
    let cmd = env::var("SSH_ORIGINAL_COMMAND").unwrap_or_default();
    if cmd.trim().is_empty() {
        log.w("shell", "Session interactive ouverte par le technicien");
        let code = Command::new("powershell.exe").arg("-NoLogo").status().ok().and_then(|s| s.code()).unwrap_or(1);
        log.w("end", &code.to_string());
        return code;
    }
    if is_transfer(&cmd) {
        log.w("xfer", &cmd);
        return shell_command(&cmd).status().ok().and_then(|s| s.code()).unwrap_or(1);
    }
    log.w("cmd", &readable(&cmd));
    let mut child = match shell_command(&cmd).stdout(Stdio::piped()).spawn() {
        Ok(c) => c,
        Err(e) => { log.w("end", &format!("échec du lancement : {e}")); return 1; }
    };
    let mut so = std::io::stdout();
    let mut inp = child.stdout.take().unwrap();
    let (mut buf, mut keep) = ([0u8; 8192], Vec::new());
    while let Ok(n) = inp.read(&mut buf) {
        if n == 0 { break; }
        if so.write_all(&buf[..n]).is_err() { break; }
        let _ = so.flush();
        if keep.len() < 8000 { keep.extend_from_slice(&buf[..n]); }
    }
    let code = child.wait().ok().and_then(|s| s.code()).unwrap_or(1);
    let txt = oem_to_string(&keep);
    if !txt.trim().is_empty() { log.w("out", txt.trim()); }
    log.w("end", &code.to_string());
    code
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn decode_encoded_command() {
        // "hostname" en UTF-16LE puis base64
        assert_eq!(readable("powershell -NoProfile -EncodedCommand aABvAHMAdABuAGEAbQBlAA=="), "hostname");
        assert_eq!(readable("cmd /c echo a"), "cmd /c echo a");
        // préfixe technique du skill (barres de progression coupées) masqué
        let b = "JABQAHIAbwBnAHIAZQBzAHMAUAByAGUAZgBlAHIAZQBuAGMAZQAgAD0AIAAnAFMAaQBsAGUAbgB0AGwAeQBDAG8AbgB0AGkAbgB1AGUAJwA7ACAAaABvAHMAdABuAGEAbQBlAA==";
        assert_eq!(readable(&format!("powershell -EncodedCommand {b}")), "hostname");
    }
    #[test]
    fn detecte_les_transferts() {
        assert!(is_transfer("scp -t C:/x"));
        assert!(is_transfer("\"C:\\Windows\\System32\\OpenSSH\\sftp-server.exe\""));
        assert!(!is_transfer("powershell -c scp"));
    }
}
