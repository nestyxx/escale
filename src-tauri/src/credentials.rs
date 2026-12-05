//! Origine des identifiants de session : SEUL point d'entrée pour obtenir clé Tailscale + clé publique SSH + durée.
//!  - Manual (version A, implémenté) : clé collée par le client, clé publique intégrée à l'exe (ou --pubkey-file).
//!  - Broker (version B, STUB volontaire, non implémenté).
use crate::{session::Config, sshcfg};

#[allow(dead_code)]
pub enum Provider { Manual, Broker }

#[derive(Debug)]
pub struct Credentials { pub auth_key: String, pub cfg: Config }

pub fn get_session_credentials(provider: Provider, base: &Config, code: &str) -> Result<Credentials, String> {
    match provider {
        Provider::Manual => {
            let code = code.trim();
            if !code.is_empty() && !sshcfg::valid_authkey(code) { return Err("Ce code de session n'a pas le bon format.".into()); }
            Ok(Credentials {
                auth_key: code.to_string(),
                cfg: Config { pubkey: base.pubkey.clone(), max_minutes: base.max_minutes, allow_user: base.allow_user.clone() },
            })
        }
        Provider::Broker => broker(code),
    }
}

/// VERSION B — contrat prévu (non implémenté) :
///   POST https://<broker-arobase>/support/redeem   corps JSON { "code": "<6-8 caractères>", "host": "<nom du PC>" }
///   200 → { "authKey": "tskey-auth-…" (usage unique, éphémère, tag:support-client),
///           "sshPublicKey": "ssh-ed25519 …" (pour CETTE session), "maxMinutes": 120 }
///   404 code inconnu/expiré · 409 déjà utilisé · 429 trop d'essais.
/// Exigences : HTTPS seul, code à usage unique et courte durée, seul le nom du PC est envoyé, la réponse n'est jamais journalisée.
fn broker(_code: &str) -> Result<Credentials, String> {
    Err("Fournisseur « Broker » non implémenté (version B).".into())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn base() -> Config { Config { pubkey: String::new(), max_minutes: 120, allow_user: None } }
    #[test] fn manual_refuse_cle_mal_formee() { assert!(get_session_credentials(Provider::Manual, &base(), "nope").is_err()); }
    #[test] fn manual_accepte_cle_valide() { assert_eq!(get_session_credentials(Provider::Manual, &base(), " tskey-auth-kABCDEF123456-XYZ ").unwrap().auth_key, "tskey-auth-kABCDEF123456-XYZ"); }
    #[test] fn broker_est_un_stub() { assert!(get_session_credentials(Provider::Broker, &base(), "ABC123").unwrap_err().contains("non implémenté")); }
}
