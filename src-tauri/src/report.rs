//! Compte rendu de l'avancement au broker (champs `etape` / `erreur` de `/status`), antivirus, rapport de fin de session.
//! Tout est « au mieux » : un broker ancien (404) ou un réseau coupé ne fait jamais échouer la session.
use crate::util::*;
use std::sync::Mutex;

static TARGET: Mutex<Option<(String, String)>> = Mutex::new(None);

/// Mémorise le broker et le code de la session (le code sert d'identifiant ; aucune donnée personnelle n'est envoyée).
pub fn set_target(broker: &str, code: &str) {
    let ok = broker.starts_with("https://") && !broker.contains(['\'', '`', '$']) && code.len() == 6 && code.chars().all(|c| c.is_ascii_digit());
    *TARGET.lock().unwrap() = if ok { Some((broker.trim_end_matches('/').to_string(), code.to_string())) } else { None };
}

/// Corps JSON envoyé à `POST {broker}/progress` : étape (texte court) et erreur éventuelle. Caractères filtrés, 200 max.
pub fn body(code: &str, etape: &str, erreur: Option<&str>) -> String {
    let clean = |s: &str| -> String { s.chars().filter(|c| !c.is_control() && !matches!(c, '"' | '\\' | '\'' | '`' | '$')).take(200).collect() };
    serde_json::json!({ "code": code, "etape": clean(etape), "erreur": erreur.map(clean).unwrap_or_default() }).to_string()
}

fn send(etape: &str, erreur: Option<&str>) {
    if dry() { return; }
    let Some((url, code)) = TARGET.lock().unwrap().clone() else { return };
    let b = body(&code, etape, erreur);
    std::thread::spawn(move || {
        let _ = ps(&format!("Invoke-RestMethod -Uri '{url}/progress' -Method Post -ContentType 'application/json' -Body '{b}' -TimeoutSec 8 | Out-Null"));
    });
}
pub fn etape(e: &str) { send(e, None) }
pub fn erreur(e: &str) { send("erreur", Some(e)) }

/// Antivirus détecté (SecurityCenter2) : le client est prévenu qu'un blocage est possible, avec l'empreinte de l'exe.
pub fn antivirus() -> Vec<String> {
    if dry() { return vec![]; }
    ps("Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntivirusProduct -EA SilentlyContinue | ForEach-Object { $_.displayName }")
        .map(|o| o.lines().map(|l| l.trim().to_string()).filter(|l| !l.is_empty() && !l.contains("Windows Defender")).collect()).unwrap_or_default()
}

pub fn sha256_exe() -> String {
    let Ok(p) = std::env::current_exe() else { return String::new() };
    ps(&format!("(Get-FileHash -LiteralPath '{}' -Algorithm SHA256).Hash", p.display().to_string().replace('\'', "''"))).unwrap_or_default()
}

/// Journalise la détection d'antivirus tiers ; renvoie un message pour la fenêtre s'il y en a un.
pub fn note_antivirus() -> Option<String> {
    let av = antivirus();
    if av.is_empty() { return None; }
    let h = sha256_exe();
    journal(&format!("ANTIVIRUS detecte : {} ; SHA-256 de Escale.exe : {h}", av.join(", ")));
    info(&format!("Antivirus détecté : {}", av.join(", ")));
    Some(format!("Antivirus détecté ({}). S'il bloque une étape, autorisez Escale dans ce logiciel ou prévenez le technicien. Empreinte SHA-256 de Escale.exe : {h}", av.join(", ")))
}

/// Vérifications de fin de session : ce qui doit avoir disparu, une ligne chacune dans le journal.
pub fn end_report() {
    if dry() { return; }
    let drive = std::env::var("SystemDrive").unwrap_or_else(|_| "C:".into());
    let script = format!(
        "$r=@(); \
         $u=Get-LocalUser -Name 'escale-support' -EA SilentlyContinue; $r += 'compte escale-support : ' + $(if($u){{'PRESENT'}}else{{'supprime'}}); \
         $r += 'profil {drive}\\Users\\escale-support : ' + $(if(Test-Path '{drive}\\Users\\escale-support'){{'PRESENT'}}else{{'supprime'}}); \
         $r += 'dossier outils Fixit : ' + $(if(Test-Path '{}'){{'PRESENT'}}else{{'supprime'}}); \
         $r += 'regle pare-feu Escale : ' + $(if(Get-NetFirewallRule -DisplayName '{}' -EA SilentlyContinue){{'PRESENTE'}}else{{'supprimee'}}); \
         $r += 'copie de l exe (bin) : ' + $(if(Test-Path '{}'){{'PRESENTE (suppression differee)'}}else{{'supprimee'}}); \
         $r += 'noeud Tailscale : ' + $(if(Test-Path '{}'){{ $j = & '{}' status --json 2>$null | ConvertFrom-Json -EA SilentlyContinue; if($j -and $j.BackendState -eq 'Running'){{'ENCORE CONNECTE'}}else{{'deconnecte'}} }}else{{'Tailscale absent'}}); \
         $r -join [char]10",
        tools_dir().display(), crate::session::FW_RULE, bin_dir().display(), tailscale_exe().display(), tailscale_exe().display());
    match ps(&script) {
        Ok(o) => { for l in o.lines().filter(|l| !l.trim().is_empty()) { journal(&format!("VERIFICATION : {}", l.trim())); } }
        Err(e) => journal(&format!("VERIFICATION impossible : {}", e.chars().take(200).collect::<String>())),
    }
    journal(&format!("RAPPORT : {drive}\\fixit-log.txt et {drive}\\escale-log.txt sont conserves (historique de transparence)."));
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn corps_sans_guillemets() {
        let b = body("123456", "Étape \"x\" $y", Some("a\\b'c"));
        assert!(!b.contains("\\\\") || b.contains("\"code\""));
        let v: serde_json::Value = serde_json::from_str(&b).unwrap();
        assert_eq!(v["code"], "123456");
        assert_eq!(v["etape"], "Étape x y");
        assert_eq!(v["erreur"], "abc");
    }
    #[test]
    fn longueur_limitee() { let v: serde_json::Value = serde_json::from_str(&body("123456", &"a".repeat(500), None)).unwrap(); assert_eq!(v["etape"].as_str().unwrap().len(), 200); }
    #[test]
    fn cible_refusee_si_http() { set_target("http://x", "123456"); assert!(TARGET.lock().unwrap().is_none()); set_target("https://x.test/", "123456"); assert_eq!(TARGET.lock().unwrap().clone().unwrap().0, "https://x.test"); set_target("", ""); }
}
