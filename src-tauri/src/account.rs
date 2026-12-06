//! Compte Windows autorisé en SSH : forme du login à donner au technicien et motif `AllowUsers` de sshd.
//!
//! Règles de Windows OpenSSH (vérifiées dans la documentation Microsoft et dans le code de sshd, `pwd.c`/`match.c`) :
//!  - sshd retrouve le compte par son SID, puis fabrique le nom `pw_name` EN MINUSCULES : le nom court pour un compte
//!    local (domaine = nom du poste), `domaine\nom` pour tout autre compte (domaine AD, `AzureAD`…) ;
//!  - `AllowUsers` compare ce `pw_name` à la lettre près : un motif avec des majuscules ne correspond jamais ;
//!  - une `\` suivie de `\`, `'`, `"` ou d'une espace est interprétée par l'analyseur de sshd_config ; une espace dans
//!    le nom impose des guillemets ; `@` sépare l'utilisateur de l'hôte (Microsoft conseille `?` à la place) ;
//!  - Microsoft précise que l'authentification par un compte Microsoft Entra ID n'est « pas prise en charge ».

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Kind {
    /// Compte local (ou compte Microsoft rattaché à un profil local) : login = nom court.
    Local,
    /// Compte d'un domaine Active Directory : login = `DOMAINE\nom`.
    Domain,
    /// Compte Microsoft Entra ID (ex-Azure AD) : `AzureAD\nom`, non pris en charge officiellement par Windows OpenSSH.
    EntraId,
    /// `MicrosoftAccount\adresse` : forme rare ; Windows OpenSSH résout normalement vers le nom local.
    MicrosoftAccount,
    /// Compte local temporaire de support (`escale-support`), créé par Escale à la place d'un compte Entra ID.
    TempSupport,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Account {
    pub kind: Kind,
    /// Forme à saisir par le technicien (`ssh -l <login>`), casse d'origine : `nom` ou `DOMAINE\nom`.
    pub login: String,
    /// Noms que sshd peut calculer pour ce compte (minuscules), une entrée par forme plausible.
    pub sshd_names: Vec<String>,
}

impl Account {
    pub fn kind_label(&self) -> &'static str {
        match self.kind {
            Kind::Local => "compte local",
            Kind::Domain => "compte de domaine Active Directory",
            Kind::EntraId => "compte Microsoft Entra ID (AzureAD)",
            Kind::MicrosoftAccount => "compte Microsoft (MicrosoftAccount)",
            Kind::TempSupport => "compte local temporaire de support (compte Entra ID non utilisable par sshd)",
        }
    }
    /// Valeur de la directive `AllowUsers`.
    pub fn allow_users(&self) -> String {
        self.sshd_names.iter().map(|n| allow_token(n)).collect::<Vec<_>>().join(" ")
    }
}

/// Analyse l'identité Windows (`DOMAINE\nom`, ou `nom`) du compte qui lance Escale.
pub fn parse(identity: &str, computer: &str) -> Account {
    let identity = identity.trim();
    let (dom, user) = match identity.split_once('\\') {
        Some((d, u)) => (d.trim(), u.trim()),
        None => ("", identity),
    };
    if dom.is_empty() || dom.eq_ignore_ascii_case(computer) {
        return Account { kind: Kind::Local, login: user.to_string(), sshd_names: vec![user.to_lowercase()] };
    }
    let full = format!("{dom}\\{user}");
    let sam = full.to_lowercase();
    if dom.eq_ignore_ascii_case("azuread") {
        return Account { kind: Kind::EntraId, login: format!("AzureAD\\{user}"), sshd_names: vec![format!("azuread\\{}", user.to_lowercase())] };
    }
    if dom.eq_ignore_ascii_case("microsoftaccount") {
        // Nom local d'abord (cas documenté), forme `microsoftaccount\…` en repli.
        let short = user.split('@').next().unwrap_or(user).to_lowercase();
        let mut names = vec![short];
        if !names.contains(&sam) { names.push(sam); }
        return Account { kind: Kind::MicrosoftAccount, login: user.to_string(), sshd_names: names };
    }
    Account { kind: Kind::Domain, login: full, sshd_names: vec![sam] }
}

/// Compte qui exécute Escale (interroge Windows une seule fois) ; repli sur les variables d'environnement.
pub fn current() -> Account {
    use std::sync::OnceLock;
    static CACHE: OnceLock<Account> = OnceLock::new();
    CACHE.get_or_init(|| {
        let pc = std::env::var("COMPUTERNAME").unwrap_or_default();
        let id = crate::util::ps("[Security.Principal.WindowsIdentity]::GetCurrent().Name").ok().filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| format!("{}\\{}", std::env::var("USERDOMAIN").unwrap_or_default(), std::env::var("USERNAME").unwrap_or_default()));
        parse(&id, &pc)
    }).clone()
}

/// Compte réellement autorisé en SSH : celui du client, sauf pour un compte Entra ID (sshd ne le retrouve pas :
/// « Invalid user ») qui est remplacé par le compte local temporaire de support.
pub fn effective_for(a: Account) -> Account {
    if a.kind == Kind::EntraId {
        Account { kind: Kind::TempSupport, login: crate::tempuser::NAME.to_string(), sshd_names: vec![crate::tempuser::NAME.to_string()] }
    } else { a }
}
pub fn effective() -> Account { effective_for(current()) }

/// Un nom devient un argument de `AllowUsers` : `@` → `?` (conseil Microsoft), guillemets si le nom contient une espace.
pub fn allow_token(name: &str) -> String {
    let n: String = name.chars().filter(|c| !c.is_control() && *c != '"').map(|c| if c == '@' { '?' } else { c }).collect();
    if n.chars().any(char::is_whitespace) { format!("\"{n}\"") } else { n }
}

/// Raison lisible d'un évènement du journal « OpenSSH/Operational » qui signale un refus, ou `None` si l'évènement est banal.
pub fn explain_sshd_event(msg: &str) -> Option<String> {
    let m = msg.to_lowercase();
    if m.contains("not listed in allowusers") || m.contains("not allowed because") {
        Some("sshd refuse le compte : son nom n'est pas celui de la liste autorisée (AllowUsers).".into())
    } else if m.contains("invalid user") {
        Some("sshd ne reconnaît pas le nom de compte utilisé par le technicien.".into())
    } else if m.contains("[preauth]") {
        Some("sshd a coupé la connexion avant la fin de l'authentification.".into())
    } else if m.contains("failed publickey") || m.contains("authentication refused") || m.contains("bad ownership") {
        Some("sshd refuse la clé du technicien (clé non trouvée pour ce compte ou droits du fichier de clés incorrects).".into())
    } else if m.contains("could not get shell") || m.contains("fatal") {
        Some("sshd signale une erreur fatale pendant la connexion.".into())
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const PC: &str = "PC-TEST";

    #[test]
    fn compte_local_nom_court_en_minuscules() {
        let a = parse("PC-TEST\\Utilisateur", PC);
        assert_eq!(a.kind, Kind::Local);
        assert_eq!(a.login, "Utilisateur");
        assert_eq!(a.allow_users(), "utilisateur");
        assert_eq!(parse("pc-test\\arobase", PC).allow_users(), "arobase"); // casse du poste ignorée
        assert_eq!(parse("utilisateur", PC).kind, Kind::Local);
    }
    #[test]
    fn compte_de_domaine() {
        let a = parse("EXEMPLE\\Jean.Dupont", PC);
        assert_eq!(a.kind, Kind::Domain);
        assert_eq!(a.login, "EXEMPLE\\Jean.Dupont");
        assert_eq!(a.allow_users(), "exemple\\jean.dupont");
    }
    #[test]
    fn compte_entra_id() {
        let a = parse("AzureAD\\Utilisateur", PC);
        assert_eq!(a.kind, Kind::EntraId);
        assert_eq!(a.login, "AzureAD\\Utilisateur");
        assert_eq!(a.allow_users(), "azuread\\utilisateur");
        assert_eq!(parse("AZUREAD\\UtilisateurExemple", PC).allow_users(), "azuread\\utilisateurexemple");
    }
    #[test]
    fn un_compte_entra_est_remplace_par_le_compte_temporaire() {
        let e = effective_for(parse("AzureAD\\Utilisateur", PC));
        assert_eq!(e.kind, Kind::TempSupport);
        assert_eq!(e.login, "escale-support");
        assert_eq!(e.allow_users(), "escale-support");
        // les autres comptes ne changent pas
        assert_eq!(effective_for(parse("PC-TEST\\Jean", PC)).login, "Jean");
        assert_eq!(effective_for(parse("EXEMPLE\\Jean", PC)).kind, Kind::Domain);
    }
    #[test]
    fn compte_microsoft() {
        let a = parse("MicrosoftAccount\\utilisateur@exemple.fr", PC);
        assert_eq!(a.kind, Kind::MicrosoftAccount);
        assert_eq!(a.sshd_names, vec!["utilisateur".to_string(), "microsoftaccount\\utilisateur@exemple.fr".to_string()]);
        // `@` remplacé par `?` dans le motif
        assert_eq!(a.allow_users(), "utilisateur microsoftaccount\\utilisateur?exemple.fr");
    }
    #[test]
    fn noms_avec_espace_et_arobase() {
        assert_eq!(parse("PC-TEST\\Jean Dupont", PC).allow_users(), "\"jean dupont\"");
        assert_eq!(parse("AzureAD\\Jean Dupont", PC).allow_users(), "\"azuread\\jean dupont\"");
        assert_eq!(allow_token("a@b"), "a?b");
        assert_eq!(allow_token("a\"b"), "ab"); // un guillemet casserait la directive
    }
    #[test]
    fn le_motif_ne_contient_jamais_de_majuscule() {
        for id in ["PC-TEST\\ÉLODIE", "EXEMPLE\\ABC", "AzureAD\\XyZ", "MicrosoftAccount\\ABC@EXEMPLE.FR", "SansDomaine"] {
            let v = parse(id, PC).allow_users();
            assert_eq!(v, v.to_lowercase(), "{id}");
        }
    }
    #[test]
    fn bloc_sshd_utilise_le_motif_en_minuscules() {
        let a = parse("AzureAD\\Utilisateur", PC);
        let b = crate::sshcfg::set_block("Port 22\r\n", &a.allow_users(), Some("100.64.0.1"), None);
        assert!(b.contains("AllowUsers azuread\\utilisateur\r\n"));
        assert!(!b.contains("AzureAD"));
    }
    #[test]
    fn explication_des_refus_sshd() {
        assert!(explain_sshd_event("sshd: User azuread\\x from 100.64.0.2 not allowed because not listed in AllowUsers").unwrap().contains("AllowUsers"));
        assert!(explain_sshd_event("sshd: Failed publickey for invalid user x from 100.64.0.2 port 5000 ssh2").is_some());
        assert!(explain_sshd_event("sshd: Failed publickey for x from 100.64.0.2").unwrap().contains("clé"));
        assert!(explain_sshd_event("sshd: Server listening on 100.64.0.1 port 22.").is_none());
    }
}
