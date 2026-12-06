//! Surveillance des refus d'authentification SSH : lit le journal « OpenSSH/Operational » pendant la session, écrit les
//! refus dans `C:\escale-log.txt` et prévient le client dans la fenêtre. Un échec ne reste plus silencieux.
use crate::{account, util::*};
use std::collections::HashSet;

/// Évènements OpenSSH (texte, un par ligne) depuis `since` (`AAAA-MM-JJTHH:MM:SS`, heure locale).
fn sshd_events(since: &str) -> Result<String, String> {
    ps(&format!(
        "$s=[datetime]'{since}'; Get-WinEvent -FilterHashtable @{{LogName='OpenSSH/Operational'; StartTime=$s}} -ErrorAction SilentlyContinue | \
         Sort-Object TimeCreated | ForEach-Object {{ ($_.Message -replace '\\s+',' ').Trim() }}"
    ))
}

/// Refus trouvés dans des lignes d'évènements : (texte brut abrégé, explication), sans les doublons de cause.
pub fn refusals(events: &str, seen: &mut HashSet<String>) -> Vec<(String, String)> {
    let mut out = Vec::new();
    for l in events.lines().map(str::trim).filter(|l| !l.is_empty()) {
        if let Some(why) = account::explain_sshd_event(l) {
            if seen.insert(why.clone()) { out.push((l.chars().take(240).collect(), why)); }
        }
    }
    out
}

/// À appeler régulièrement pendant la session : renvoie les NOUVEAUX refus (déjà écrits dans le journal).
pub struct Watcher { since: String, seen: HashSet<String>, lines: HashSet<String>, n: u32 }
impl Watcher {
    pub fn new() -> Self { Watcher { since: chrono::Local::now().format("%Y-%m-%dT%H:%M:%S").to_string(), seen: HashSet::new(), lines: HashSet::new(), n: 0 } }
    pub fn poll(&mut self) -> Vec<String> {
        if dry() { return vec![]; }
        let Ok(ev) = sshd_events(&self.since) else { return vec![] };
        // Tous les évènements sshd de la session (sans filtre, bruit connu exclu, 80 au plus) : un échec ne reste jamais muet.
        for l in ev.lines().map(str::trim).filter(|l| !l.is_empty() && !l.contains("write access is granted")) {
            if self.n < 80 && self.lines.insert(l.to_string()) { self.n += 1; journal(&format!("SSHD EVENEMENT : {}", l.chars().take(300).collect::<String>())); }
        }
        refusals(&ev, &mut self.seen).into_iter().map(|(raw, why)| {
            warn(&format!("Refus SSH : {why} [{raw}]"));
            journal(&format!("SSH REFUS : {why} | {raw}"));
            why
        }).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn repere_les_refus_et_evite_les_doublons() {
        let ev = "sshd: Server listening on 100.64.0.1 port 22.\n\
                  sshd: Failed publickey for invalid user x from 100.64.0.2 port 1 ssh2\n\
                  sshd: Failed publickey for invalid user x from 100.64.0.2 port 2 ssh2\n\
                  sshd: User azuread\\x from 100.64.0.2 not allowed because not listed in AllowUsers\n";
        let mut seen = HashSet::new();
        let r = refusals(ev, &mut seen);
        assert_eq!(r.len(), 2);
        assert!(refusals(ev, &mut seen).is_empty()); // déjà signalés
    }
}
