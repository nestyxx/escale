//! Origine des identifiants de session : SEUL point d'entrée pour obtenir clé de pré-autorisation Headscale + serveur + clé publique SSH + durée.
//!  - Broker (par défaut) : le client tape un code à 6 chiffres ; Escale l'échange auprès du broker (voir docs/broker.md).
//!  - Direct : le client colle une clé de pré-autorisation (hskey-… ; avec --login-server) ; la clé publique SSH vient de l'exe (ou --pubkey-file).
//!    Mode utile sans broker (auto-hébergement minimal, tests).
use crate::{session::Config, sshcfg, util::{ps, warn, error}};
use serde_json::Value;

#[derive(Debug, PartialEq)]
pub enum Provider { Broker, Direct }

#[derive(Debug)]
pub struct Credentials { pub auth_key: String, pub cfg: Config }

/// 6 chiffres → broker ; « hskey-… » (ou « tskey-… ») → direct.
pub fn provider_for(code: &str) -> Result<Provider, String> {
    let c = code.trim();
    if c.len() == 6 && c.chars().all(|x| x.is_ascii_digit()) { Ok(Provider::Broker) }
    else if c.starts_with("tskey-") || c.starts_with("hskey-") { Ok(Provider::Direct) }
    else { Err("Le code doit comporter 6 chiffres.".into()) }
}

pub fn get_session_credentials(base: &Config, broker_url: &str, code: &str) -> Result<Credentials, String> {
    let code = code.trim();
    match provider_for(code)? {
        Provider::Direct => {
            if !sshcfg::valid_authkey(code) { return Err("Ce code de session n'a pas le bon format.".into()); }
            Ok(Credentials { auth_key: code.into(), cfg: Config { pubkey: base.pubkey.clone(), max_minutes: base.max_minutes, allow_user: base.allow_user.clone(), host: None, login_server: base.login_server.clone() } })
        }
        Provider::Broker => {
            if broker_url.is_empty() { return Err("Ce Escale n'est pas configuré pour un code à 6 chiffres (adresse du broker absente).".into()); }
            let mut c = redeem(base, broker_url, code)?;
            // Le technicien connaît le code : le poste s'appelle donc escale-<code> (rien d'autre à communiquer).
            c.cfg.host = Some(format!("escale-{code}"));
            Ok(c)
        }
    }
}

/// Compte Windows qui lance Escale, sous la forme exacte du login SSH : `nom` (compte local) ou « DOMAINE\nom » (domaine, AzureAD).
/// Le broker le renvoie tel quel au technicien dans `/status` (champ `user`).
fn account_name() -> String {
    crate::account::effective().login.chars().filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '\\' | ' ' | '@' | '-')).take(80).collect()
}

fn pc_name() -> String {
    std::env::var("COMPUTERNAME").unwrap_or_else(|_| "pc".into()).chars().filter(|c| c.is_ascii_alphanumeric() || *c == '-').take(30).collect()
}

fn redeem(base: &Config, broker_url: &str, code: &str) -> Result<Credentials, String> {
    if !broker_url.starts_with("https://") { return Err("L'adresse du broker doit être en HTTPS.".into()); }
    if broker_url.contains('\'') || broker_url.contains('`') || broker_url.contains('$') { return Err("Adresse du broker invalide.".into()); }
    let url = format!("{}/redeem", broker_url.trim_end_matches('/'));
    // code = 6 chiffres ; host = [A-Za-z0-9-] ; user = compte Windows (caractères filtrés) : aucun guillemet possible dans le corps.
    let body = serde_json::json!({ "code": code, "host": pc_name(), "user": account_name() }).to_string();
    let script = format!(
        "try {{ $r = Invoke-RestMethod -Uri '{url}' -Method Post -ContentType 'application/json' -Body '{body}' -TimeoutSec 25; $r | ConvertTo-Json -Compress }}          catch {{ $c = 0; if($_.Exception.Response){{ $c = [int]$_.Exception.Response.StatusCode }}; throw (\"HTTP $c : \" + $_.Exception.Message) }}"
    );
    // Échec réseau (HTTP 0) : jusqu'à 3 essais. Le broker accepte un nouvel essai du même poste pendant 3 minutes.
    let mut last = String::new();
    let mut out = None;
    for essai in 1..=3 {
        match ps(&script) {
            Ok(o) => { out = Some(o); break; }
            Err(e) => {
                let http0 = e.contains("HTTP 0");
                warn(&format!("Échange du code, essai {essai}/3 : {}", e.chars().take(300).collect::<String>()));
                last = e;
                if !http0 { break; }
                std::thread::sleep(std::time::Duration::from_secs(3));
            }
        }
    }
    let out = match out {
        Some(o) => o,
        None => {
            let e = last;
            error(&format!("Échange du code impossible : {}", e.chars().take(300).collect::<String>()));
            return Err(if e.contains("HTTP 404") { "Code inconnu ou expiré. Redemandez un code au technicien.".to_string() }
            else if e.contains("HTTP 409") { "Ce code a déjà été utilisé. Redemandez un code au technicien.".to_string() }
            else if e.contains("HTTP 429") { "Trop d'essais. Patientez quelques minutes.".to_string() }
            else if e.contains("HTTP 0") { "Impossible de joindre le serveur Arobase. Vérifiez la connexion Internet.".to_string() }
            else { format!("Le serveur a refusé le code ({}).", e.chars().take(120).collect::<String>()) });
        }
    };
    parse_redeem(base, &out)
}

/// Réponse du broker : { "authKey": "hskey-auth-…", "login_server": "https://…", "sshPublicKey": "ssh-ed25519 …", "maxMinutes": 120 }
pub fn parse_redeem(base: &Config, json: &str) -> Result<Credentials, String> {
    let v: Value = serde_json::from_str(json).map_err(|_| "Réponse du serveur illisible.".to_string())?;
    let key = v["authKey"].as_str().unwrap_or("");
    if !sshcfg::valid_authkey(key) { return Err("Le serveur a renvoyé une clé de session invalide.".into()); }
    let pubkey = sshcfg::validate_pubkey(v["sshPublicKey"].as_str().unwrap_or("")).map_err(|e| format!("Clé SSH du serveur invalide : {e}"))?;
    let max = v["maxMinutes"].as_u64().map(|m| m.clamp(5, 480) as u32).unwrap_or(base.max_minutes);
    // Adresse du serveur de contrôle : fournie par le broker (jamais écrite dans le dépôt). Obligatoire sauf clé Tailscale classique.
    let ls = v["login_server"].as_str().or_else(|| v["loginServer"].as_str()).unwrap_or("");
    let login_server = if ls.is_empty() {
        if key.starts_with("tskey-") { None } else { return Err("Le serveur n'a pas renvoyé l'adresse du réseau de connexion.".into()); }
    } else { Some(sshcfg::valid_login_server(ls)?) };
    Ok(Credentials { auth_key: key.into(), cfg: Config { pubkey, max_minutes: max, allow_user: base.allow_user.clone(), host: None, login_server } })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn base() -> Config { Config { pubkey: String::new(), max_minutes: 120, allow_user: None, host: None, login_server: None } }
    #[test] fn aiguillage_selon_le_code() {
        assert_eq!(provider_for("123456").unwrap(), Provider::Broker);
        assert_eq!(provider_for(" tskey-auth-abc ").unwrap(), Provider::Direct);
        assert!(provider_for("12345").is_err() && provider_for("12345a").is_err() && provider_for("").is_err());
    }
    #[test] fn direct_refuse_cle_mal_formee() { assert!(get_session_credentials(&base(), "", "tskey-x").is_err()); }
    #[test] fn broker_sans_adresse() { assert!(get_session_credentials(&base(), "", "123456").unwrap_err().contains("broker")); }
    #[test] fn broker_http_refuse() { assert!(get_session_credentials(&base(), "http://x.test", "123456").unwrap_err().contains("HTTPS")); }
    #[test] fn reponse_headscale() {
        let j = r#"{"authKey":"hskey-auth-AbCdEf-0123456789abcdefghijklmnop","login_server":"https://hs.exemple.test/","sshPublicKey":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEEXAMPLE x"}"#;
        let c = parse_redeem(&base(), j).unwrap();
        assert_eq!(c.cfg.login_server.as_deref(), Some("https://hs.exemple.test"));
        // Clé Headscale sans adresse de serveur, ou adresse non HTTPS : refus.
        assert!(parse_redeem(&base(), &j.replace(r#""login_server":"https://hs.exemple.test/","#, "")).is_err());
        assert!(parse_redeem(&base(), &j.replace("https://hs", "http://hs")).is_err());
    }
    #[test] fn reponse_valide() {
        let c = parse_redeem(&base(), r#"{"authKey":"tskey-auth-kABCDEF123456-XYZ","sshPublicKey":"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLEEXAMPLE x","maxMinutes":999}"#).unwrap();
        assert_eq!(c.cfg.max_minutes, 480); assert!(c.cfg.pubkey.starts_with("ssh-ed25519 "));
    }
    #[test] fn reponse_invalide() {
        assert!(parse_redeem(&base(), "pas du json").is_err());
        assert!(parse_redeem(&base(), r#"{"authKey":"x","sshPublicKey":"y"}"#).is_err());
        assert!(parse_redeem(&base(), r#"{"authKey":"tskey-auth-kABCDEF123456-XYZ","sshPublicKey":"-----BEGIN OPENSSH PRIVATE KEY-----"}"#).is_err());
    }
}
