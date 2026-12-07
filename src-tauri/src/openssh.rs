//! Installation et retrait d'OpenSSH Server, et recherche de `sshd.exe`.
//!
//! Ordre d'installation (le premier qui réussit gagne) :
//!   1. MSI officiel de Microsoft (projet Win32-OpenSSH), téléchargé directement : empreinte SHA-256 intégrée à Escale
//!      ET signature Authenticode « Microsoft Corporation » vérifiées avant toute installation. Quelques secondes.
//!   2. winget (`Microsoft.OpenSSH.Preview`), qui installe le même MSI (empreinte vérifiée par winget).
//!   3. Composant facultatif de Windows (`Add-WindowsCapability`) : lent, et indisponible sur certaines versions.
//!
//! Même schéma que pour Tailscale (téléchargement chez l'éditeur, puis winget).
use std::path::PathBuf;

pub const MSI_URL: &str = "https://github.com/PowerShell/Win32-OpenSSH/releases/download/10.4.0.0p1-Preview/OpenSSH-Win64-v10.4.0.0.msi";
pub const MSI_SHA256: &str = "788D8643464A01EB63640A2FD746F9ED23D106B5A901A35F88DC8CD40E446AC9";
pub const MSI_PRODUCT_CODE: &str = "{C3DFF1A5-DB4C-4B49-9FC7-346BAA182D99}";
pub const WINGET_ID: &str = "Microsoft.OpenSSH.Preview";
/// Nom de la règle de pare-feu entrante que le MSI crée (port 22, toutes adresses) : désactivée aussitôt.
/// Repère de la configuration provisoire posée avant le MSI (remplacée par Escale à l'étape de durcissement).
pub const STUB_MARK: &str = "# Escale-stub";
pub const MSI_FIREWALL_RULE: &str = "OpenSSH SSH Server*";

/// Modes d'installation enregistrés dans l'état de session (`State.openssh_how`).
pub const HOW_MSI: &str = "msi";
pub const HOW_WINGET: &str = "winget";
pub const HOW_WINDOWS: &str = "windows";

/// Script PowerShell d'installation. Écrit en dernière ligne le mode utilisé (`msi`, `winget` ou `windows`).
/// Après un MSI, le service `sshd` (démarrage automatique par défaut) est aussitôt arrêté et désactivé, ainsi que
/// `ssh-agent` et la règle de pare-feu du MSI : Escale reconfigure ensuite sshd (écoute sur l'adresse Tailscale seule).
pub fn install_script(tmp: &str) -> String {
    r##"$errs=@(); $how=$null
function Test-Sshd { if(-not (Get-Service sshd -EA SilentlyContinue)){ throw 'Service sshd introuvable apres installation.' } }
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  New-Item -ItemType Directory -Force '@TMP@' | Out-Null
  $msi = Join-Path '@TMP@' 'openssh.msi'
  try {
    # Le MSI démarre sshd dès son installation, avec la configuration par défaut (écoute partout, mot de passe accepté).
    # Une configuration minimale posée AVANT (écoute locale seulement, mot de passe refusé) réduit cette fenêtre à rien.
    $cfg = Join-Path $env:ProgramData 'ssh\sshd_config'
    if(-not (Test-Path $cfg)){
      New-Item -ItemType Directory -Force (Split-Path $cfg) | Out-Null
      Set-Content -Path $cfg -Value "# Escale-stub`r`nListenAddress 127.0.0.1`r`nPasswordAuthentication no`r`nPubkeyAuthentication yes" -Encoding ascii
    }
    Invoke-WebRequest -Uri '@URL@' -OutFile $msi -UseBasicParsing -TimeoutSec 180
    $h = (Get-FileHash $msi -Algorithm SHA256).Hash
    if($h -ne '@SHA@'){ throw "empreinte inattendue ($h)" }
    $sig = Get-AuthenticodeSignature $msi
    if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation'){ throw "signature non valide ($($sig.Status))" }
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait -PassThru
    if($p.ExitCode -notin 0,3010){ throw "msiexec code $($p.ExitCode)" }
  } finally { Remove-Item $msi -Force -EA SilentlyContinue }
  Test-Sshd; $how='msi'
} catch { $errs += "telechargement direct : $($_.Exception.Message)" }
if(-not $how){ try {
  if(-not (Get-Command winget.exe -EA SilentlyContinue)){ throw 'winget absent' }
  & winget.exe install --id @WINGET@ -e --silent --accept-package-agreements --accept-source-agreements | Out-Null
  if($LASTEXITCODE -ne 0){ throw "winget code $LASTEXITCODE" }
  Test-Sshd; $how='winget'
} catch { $errs += "winget : $($_.Exception.Message)" } }
if(-not $how){ try {
  Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
  Test-Sshd; $how='windows'
} catch { $errs += "composant Windows : $($_.Exception.Message)" } }
if(-not $how){ throw ($errs -join ' | ') }
if($how -ne 'windows'){
  foreach($n in 'sshd','ssh-agent'){ $s = Get-Service $n -EA SilentlyContinue; if($s){ if($s.Status -ne 'Stopped'){ Stop-Service $n -Force -EA SilentlyContinue }; Set-Service $n -StartupType Disabled } }
  Get-NetFirewallRule -DisplayName '@RULE@' -EA SilentlyContinue | Disable-NetFirewallRule -EA SilentlyContinue
}
Write-Output $how"##
        .replace("@TMP@", tmp)
        .replace("@URL@", MSI_URL)
        .replace("@SHA@", MSI_SHA256)
        .replace("@WINGET@", WINGET_ID)
        .replace("@RULE@", MSI_FIREWALL_RULE)
}

/// Script de retrait : le MSI (code produit connu, sinon nom d'affichage « OpenSSH » de Microsoft) pour `msi` et
/// `winget` ; le composant Windows pour `windows` ; les deux (sans effet s'il n'y a rien) si l'installation a été
/// interrompue avant d'enregistrer son mode.
pub fn uninstall_script(how: &str) -> String {
    let msi = how != HOW_WINDOWS;
    let cap = how != HOW_MSI && how != HOW_WINGET;
    let mut s = String::new();
    if msi {
        s.push_str(&format!(
            r##"$e = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*' -EA SilentlyContinue | Where-Object {{ $_.PSChildName -eq '{MSI_PRODUCT_CODE}' -or ($_.DisplayName -eq 'OpenSSH' -and $_.Publisher -like 'Microsoft*') }} | Select-Object -First 1
if($e -and $e.PSChildName -match '^\{{'){{ $p = Start-Process msiexec.exe -ArgumentList "/x $($e.PSChildName) /qn /norestart" -Wait -PassThru; if($p.ExitCode -notin 0,3010,1605){{ throw "msiexec /x code $($p.ExitCode)" }} }}
"##));
    }
    if cap {
        s.push_str("Remove-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null\n");
    }
    s
}

/// Extrait le chemin de `sshd.exe` d'une sortie `reg query HKLM\SYSTEM\CurrentControlSet\Services\sshd /v ImagePath`.
pub fn parse_image_path(reg_output: &str, system_root: &str) -> Option<PathBuf> {
    let line = reg_output.lines().find(|l| l.trim_start().starts_with("ImagePath"))?;
    let after = &line[line.find("REG_")?..];
    let value = after.split_once(char::is_whitespace)?.1.trim();
    let expanded = value.replace("%SystemRoot%", system_root).replace("%systemroot%", system_root);
    let lower = expanded.to_ascii_lowercase();
    let end = lower.find("sshd.exe")? + "sshd.exe".len();
    let path = expanded[..end].trim().trim_matches('"').to_string();
    if path.is_empty() { None } else { Some(PathBuf::from(path)) }
}

/// `Escale.exe --test-openssh` : essaie, SANS session ni Tailscale, la chaîne complète d'installation d'OpenSSH Server
/// (MSI vérifié, winget, composant Windows), contrôle l'état obtenu (service arrêté et désactivé, pare-feu, port 22),
/// puis désinstalle et contrôle que tout a disparu. Compte rendu dans la console et dans `<ProgramData>\Escale\test-openssh.txt`.
/// Ne fait rien si OpenSSH Server est déjà présent (le poste n'est pas modifié).
pub fn self_test() {
    use crate::util::*;
    use std::time::Instant;
    const ETAT: &str = r##"$s=Get-Service sshd; "sshd $($s.StartType)|$($s.Status)"; $a=Get-Service ssh-agent -EA SilentlyContinue; if($a){ "agent $($a.StartType)|$($a.Status)" }; $r=@(Get-NetFirewallRule -DisplayName 'OpenSSH SSH Server*' -EA SilentlyContinue); "regles pare-feu OpenSSH : $($r.Count) dont activees : $(@($r | Where-Object Enabled -eq 'True').Count)"; "port 22 en ecoute : $(@(Get-NetTCPConnection -LocalPort 22 -State Listen -EA SilentlyContinue).Count)""##;
    const RESTE: &str = r##"$pf="$env:ProgramFiles\OpenSSH"; "service sshd : $(if(Get-Service sshd -EA SilentlyContinue){'PRESENT'}else{'supprime'})"; "dossier Program Files OpenSSH : $(if(Test-Path $pf){'PRESENT'}else{'supprime'})"; "regles pare-feu OpenSSH : $(@(Get-NetFirewallRule -DisplayName 'OpenSSH SSH Server*' -EA SilentlyContinue).Count)"; "PATH machine contient OpenSSH : $((([Environment]::GetEnvironmentVariable('Path','Machine')) -split ';') -contains $pf)"; "dossier ProgramData ssh : $(if(Test-Path "$env:ProgramData\ssh"){'PRESENT'}else{'absent'})""##;
    let mut rapport: Vec<String> = Vec::new();
    let mut say = |l: String| { println!("{l}"); rapport.push(l); };
    say(format!("Escale --test-openssh : {}", chrono::Local::now().format("%Y-%m-%d %H:%M:%S")));
    let present = ps("if(Get-Service sshd -EA SilentlyContinue){'oui'}else{'non'}").unwrap_or_default();
    if present == "oui" {
        say(format!("OpenSSH Server est DEJA present (sshd : {}). Test d'installation non fait : le poste n'est pas modifie.", sshd_exe().display()));
    } else {
        let ssh_avant = ssh_dir().join("sshd_config").exists();
        let t = Instant::now();
        match ps(&install_script(&tmp_dir().to_string_lossy())) {
            Ok(o) => {
                let how = o.lines().last().unwrap_or("").trim().to_string();
                say(format!("INSTALLATION : OK par '{how}' en {} s ; sshd : {}", t.elapsed().as_secs(), sshd_exe().display()));
                for l in ps(ETAT).unwrap_or_else(|e| format!("lecture impossible : {e}")).lines() { say(format!("  etat apres installation : {l}")); }
                let t2 = Instant::now();
                match ps(&uninstall_script(&how)) {
                    Ok(_) => say(format!("RETRAIT : OK en {} s", t2.elapsed().as_secs())),
                    Err(e) => say(format!("RETRAIT : ECHEC : {e}")),
                }
                if !ssh_avant { match remove_dir_retry(&ssh_dir()) { Ok(()) => say("  fichiers de test dans ProgramData ssh : supprimes".to_string()), Err(e) => say(format!("  fichiers de test dans ProgramData ssh : NON supprimes ({e})")) } }
                for l in ps(RESTE).unwrap_or_else(|e| format!("lecture impossible : {e}")).lines() { say(format!("  apres retrait : {l}")); }
            }
            Err(e) => say(format!("INSTALLATION : ECHEC apres {} s : {e}", t.elapsed().as_secs())),
        }
    }
    let f = work_dir().join("test-openssh.txt");
    let _ = std::fs::create_dir_all(work_dir());
    let _ = std::fs::write(&f, format!("{}\r\n", rapport.join("\r\n")));
    println!("Compte rendu : {}", f.display());
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn script_d_installation_complet() {
        let s = install_script("C:\\ProgramData\\Escale\\tmp");
        assert!(s.contains(MSI_URL) && s.contains(MSI_SHA256) && s.contains(WINGET_ID));
        assert!(s.contains("Get-AuthenticodeSignature") && s.contains("Microsoft Corporation"));
        assert!(s.contains("Add-WindowsCapability"));
        assert!(!s.contains("@TMP@") && !s.contains("@URL@") && !s.contains("@SHA@") && !s.contains("@WINGET@") && !s.contains("@RULE@"));
        // le MSI passe avant winget, qui passe avant le composant Windows
        let (a, b, c) = (s.find("Invoke-WebRequest").unwrap(), s.find("winget.exe install").unwrap(), s.find("Add-WindowsCapability").unwrap());
        assert!(a < b && b < c);
    }

    #[test]
    fn empreinte_et_code_produit_bien_formes() {
        assert_eq!(MSI_SHA256.len(), 64);
        assert!(MSI_SHA256.chars().all(|c| c.is_ascii_hexdigit() && !c.is_ascii_lowercase()));
        assert!(MSI_URL.starts_with("https://github.com/PowerShell/Win32-OpenSSH/releases/download/"));
        assert!(MSI_PRODUCT_CODE.starts_with('{') && MSI_PRODUCT_CODE.ends_with('}'));
    }

    #[test]
    fn retrait_selon_le_mode() {
        let m = uninstall_script(HOW_MSI);
        assert!(m.contains("msiexec.exe") && !m.contains("Remove-WindowsCapability"));
        let w = uninstall_script(HOW_WINDOWS);
        assert!(w.contains("Remove-WindowsCapability") && !w.contains("msiexec.exe"));
        let inconnu = uninstall_script("");
        assert!(inconnu.contains("msiexec.exe") && inconnu.contains("Remove-WindowsCapability"));
        assert!(uninstall_script(HOW_WINGET).contains("msiexec.exe"));
    }

    #[test]
    fn chemin_de_sshd_depuis_le_service() {
        let msi = "\r\nHKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Services\\sshd\r\n    ImagePath    REG_EXPAND_SZ    \"C:\\Program Files\\OpenSSH\\sshd.exe\"\r\n";
        assert_eq!(parse_image_path(msi, "C:\\WINDOWS").unwrap(), PathBuf::from("C:\\Program Files\\OpenSSH\\sshd.exe"));
        let win = "    ImagePath    REG_EXPAND_SZ    %SystemRoot%\\System32\\OpenSSH\\sshd.exe\r\n";
        assert_eq!(parse_image_path(win, "C:\\WINDOWS").unwrap(), PathBuf::from("C:\\WINDOWS\\System32\\OpenSSH\\sshd.exe"));
        let args = "    ImagePath    REG_SZ    \"C:\\Program Files\\OpenSSH\\sshd.exe\" -f x\r\n";
        assert_eq!(parse_image_path(args, "C:\\WINDOWS").unwrap(), PathBuf::from("C:\\Program Files\\OpenSSH\\sshd.exe"));
        assert!(parse_image_path("ERREUR : introuvable", "C:\\WINDOWS").is_none());
    }

    /// Les scripts générés doivent être de la syntaxe PowerShell valide (analyseur de PowerShell, sans exécution).
    #[test]
    fn scripts_powershell_de_syntaxe_valide() {
        for (nom, script) in [
            ("installation", install_script("C:\\ProgramData\\Escale\\tmp")),
            ("retrait msi", uninstall_script(HOW_MSI)),
            ("retrait windows", uninstall_script(HOW_WINDOWS)),
            ("retrait inconnu", uninstall_script("")),
        ] {
            let f = std::env::temp_dir().join(format!("escale-syntaxe-{}-{}.ps1", std::process::id(), nom.replace(' ', "_")));
            std::fs::write(&f, &script).unwrap();
            let cmd = format!("$e=$null; [void][System.Management.Automation.Language.Parser]::ParseFile('{}',[ref]$null,[ref]$e); if($e){{ $e | % {{ $_.Message }}; exit 1 }}", f.display());
            let out = std::process::Command::new("powershell.exe").args(["-NoProfile", "-Command", &cmd]).output().unwrap();
            let _ = std::fs::remove_file(&f);
            assert!(out.status.success(), "{nom} : {}", String::from_utf8_lossy(&out.stdout));
        }
    }
}
