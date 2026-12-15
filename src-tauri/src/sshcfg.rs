//! Édition pure (testable) de sshd_config et des clés autorisées.
pub const BEGIN: &str = "# BEGIN Escale (ne pas modifier : retiré automatiquement)";
pub const END: &str = "# END Escale";
pub const KEY_TAG: &str = "escale-session";

fn lines(s: &str) -> Vec<String> { s.lines().map(|l| l.to_string()).collect() }
fn join(v: &[String]) -> String { if v.is_empty() { String::new() } else { v.join("\r\n") + "\r\n" } }

pub fn remove_block(existing: &str) -> String {
    let mut out = Vec::new();
    let mut skip = false;
    for l in lines(existing) {
        if l == BEGIN { skip = true; continue; }
        if l == END { skip = false; continue; }
        if !skip { out.push(l); }
    }
    join(&out)
}

/// Bloc durci placé EN TÊTE (sshd : la première valeur l'emporte).
pub fn set_block(existing: &str, user: &str, listen: Option<&str>, force: Option<&str>) -> String {
    let mut b: Vec<String> = vec![
        BEGIN.into(), "PubkeyAuthentication yes".into(), "PasswordAuthentication no".into(),
        "KbdInteractiveAuthentication no".into(), "PermitEmptyPasswords no".into(),
        "AuthenticationMethods publickey".into(), format!("AllowUsers {user}"), "LogLevel INFO".into(),
        "MaxAuthTries 3".into(), "LoginGraceTime 30".into(), "ClientAliveInterval 60".into(), "ClientAliveCountMax 3".into(),
    ];
    if let Some(ip) = listen { b.push(format!("ListenAddress {ip}")); }
    if let Some(f) = force { b.push(format!("ForceCommand {f}")); }
    b.push(END.into());
    b.extend(lines(&remove_block(existing)));
    join(&b)
}

pub fn remove_key(existing: &str) -> String {
    join(&lines(existing).into_iter().filter(|l| !l.trim().is_empty() && !l.contains(KEY_TAG)).collect::<Vec<_>>())
}
pub fn add_key(existing: &str, pubkey: &str) -> String {
    let mut v = lines(&remove_key(existing));
    v.push(format!("{pubkey} {KEY_TAG}"));
    join(&v)
}

/// Valide une clé publique SSH ; renvoie "type base64" (commentaire retiré). Refuse les clés privées.
pub fn validate_pubkey(raw: &str) -> Result<String, String> {
    if raw.contains("PRIVATE KEY") { return Err("Clé PRIVÉE refusée : fournissez uniquement la clé publique (.pub).".into()); }
    let line = raw.lines().map(str::trim).find(|l| !l.is_empty()).ok_or("Aucune clé publique SSH fournie.")?;
    let mut p = line.split_whitespace();
    let (t, k) = (p.next().unwrap_or(""), p.next().unwrap_or(""));
    let ok_t = matches!(t, "ssh-ed25519" | "ssh-rsa" | "sk-ssh-ed25519@openssh.com") || t.starts_with("ecdsa-sha2-nistp");
    if !ok_t || k.len() < 20 || !k.chars().all(|c| c.is_ascii_alphanumeric() || "+/=".contains(c)) {
        return Err("Format de clé publique SSH non reconnu.".into());
    }
    Ok(format!("{t} {k}"))
}

/// Clé de pré-autorisation : Headscale (« hskey-auth-… » ou ancienne forme hexadécimale) ou Tailscale (« tskey-… », tests).
pub fn valid_authkey(s: &str) -> bool {
    s.len() >= 16 && s.len() <= 200 && s.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

/// Adresse du serveur de contrôle (Headscale) renvoyée par le broker : HTTPS, sans caractère spécial pour un shell.
/// Retourne l'adresse sans « / » final.
pub fn valid_login_server(s: &str) -> Result<String, String> {
    let u = s.trim().trim_end_matches('/');
    let ok = u.starts_with("https://") && u.len() > 10 && u.len() <= 200
        && u[8..].chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | ':' | '/' | '_'));
    if ok { Ok(u.to_string()) } else { Err("Adresse du serveur de connexion invalide (HTTPS attendu).".into()) }
}

#[cfg(test)]
mod tests {
    use super::*;
    const ORIG: &str = "Port 22\r\nMatch Group administrators\r\n  AuthorizedKeysFile x\r\n";
    #[test]
    fn bloc_en_tete_et_idempotent() {
        let a = set_block(ORIG, "alex", Some("100.1.2.3"), Some("powershell -File x.ps1"));
        let b = set_block(&a, "alex", Some("100.1.2.3"), Some("powershell -File x.ps1"));
        assert_eq!(a, b);
        assert!(a.starts_with(BEGIN) && a.contains("PasswordAuthentication no") && a.contains("AllowUsers alex") && a.contains("ListenAddress 100.1.2.3") && a.contains("ForceCommand powershell -File x.ps1"));
        assert_eq!(a.matches(BEGIN).count(), 1);
    }
    #[test]
    fn retrait_restaure_l_original() { assert_eq!(remove_block(&set_block(ORIG, "a", None, None)), ORIG); }
    #[test]
    fn cles_autres_conservees() {
        let o = "ssh-ed25519 AAAAOTHER autre\r\n";
        let a = add_key(o, "ssh-ed25519 AAAAOURKEYOURKEYOURKEY");
        assert_eq!(a.lines().count(), 2);
        assert_eq!(remove_key(&a), o);
        assert_eq!(remove_key(&add_key("", "ssh-ed25519 AAAAOURKEYOURKEYOURKEY")), "");
    }
    #[test]
    fn validation_cle_publique() {
        assert_eq!(validate_pubkey("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEEXAMPLE test@pc").unwrap(), "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEEXAMPLE");
        assert!(validate_pubkey("-----BEGIN OPENSSH PRIVATE KEY-----\nxxx").unwrap_err().contains("PRIVÉE"));
        assert!(validate_pubkey("bonjour").is_err());
        assert!(validate_pubkey("").is_err());
    }
    #[test]
    fn validation_cle_tailscale() {
        assert!(valid_authkey("tskey-auth-kABCDEF123456-XYZ"));
        assert!(valid_authkey("hskey-auth-AbCdEf-0123456789abcdefghijklmnop"));
        assert!(!valid_authkey("pas-une-cle") && !valid_authkey("tskey-"));
        assert!(!valid_authkey("hskey-auth-abcdefghijkl'; calc ;"));
    }
    #[test]
    fn validation_serveur_de_connexion() {
        assert_eq!(valid_login_server("https://headscale.exemple.test/").unwrap(), "https://headscale.exemple.test");
        assert!(valid_login_server("http://headscale.exemple.test").is_err());
        assert!(valid_login_server("https://a.test' ; x").is_err());
        assert!(valid_login_server("").is_err());
    }
}
