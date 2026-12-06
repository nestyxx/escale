//! Compte local temporaire de support, créé UNIQUEMENT quand le compte du client est un compte Microsoft Entra ID
//! (sshd Windows, qui tourne en SYSTEM, ne sait pas retrouver ces comptes : « Invalid user »).
//!  - nom fixe `escale-support`, membre des Administrateurs (par SID, indépendant de la langue) ;
//!  - mot de passe aléatoire que personne ne connaît (jamais affiché, jamais écrit) ; sshd n'accepte que la clé jetable ;
//!  - masqué de l'écran de connexion ; supprimé avec son profil à la fin de la session (et par la tâche de secours) ;
//!  - un compte du même nom qui n'a pas été créé par Escale n'est jamais touché.
use crate::util::*;

pub const NAME: &str = "escale-support";
/// Repère mis dans la description : seul un compte portant ce texte est supprimé par Escale.
pub const MARK: &str = "Compte temporaire Escale";
/// Description du compte : Windows limite ce champ à 48 caractères (New-LocalUser refuse au-delà).
pub const DESCRIPTION: &str = "Compte temporaire Escale (support Arobase)";
const HIDE_KEY: &str = r"HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon\SpecialAccounts\UserList";

pub fn create_script() -> String {
    format!(
r#"$u='{NAME}'
if(Get-LocalUser -Name $u -EA SilentlyContinue){{ throw "Un compte local '$u' existe déjà et n'a pas été créé par cette session : arrêt, rien n'est modifié." }}
$p = -join ((1..3) | ForEach-Object {{ [guid]::NewGuid().ToString('N') }}); $p = $p + 'Aa1!'
New-LocalUser -Name $u -Password (ConvertTo-SecureString $p -AsPlainText -Force) -PasswordNeverExpires -AccountNeverExpires -UserMayNotChangePassword -Description '{DESCRIPTION}' | Out-Null
$p = $null
Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $u
New-Item -Path '{HIDE_KEY}' -Force | Out-Null
New-ItemProperty -Path '{HIDE_KEY}' -Name $u -Value 0 -PropertyType DWord -Force | Out-Null"#)
}

pub fn remove_script() -> String {
    format!(
r#"$u='{NAME}'
$d = Join-Path $env:SystemDrive "Users\$u"
$x = Get-LocalUser -Name $u -EA SilentlyContinue
if($x -and $x.Description -notlike '{MARK}*'){{
  # Compte du même nom qu'Escale n'a pas créé : on n'y touche pas.
}} elseif($x -or (Test-Path -LiteralPath $d)){{
  # 1. fermer ce qui tourne encore sous ce compte (un profil chargé ne se supprime pas), décharger sa ruche
  Get-Process -IncludeUserName -EA SilentlyContinue | Where-Object {{ $_.UserName -like '*\$u' }} | Stop-Process -Force -EA SilentlyContinue
  Start-Sleep -Seconds 2
  if($x){{ & reg.exe unload "HKU\$($x.SID.Value)" 2>&1 | Out-Null }}
  # 2. profil Windows (ruche, dossier), 3. compte, 4. dossier restant (5 essais)
  if($x){{ Get-CimInstance Win32_UserProfile -EA SilentlyContinue | Where-Object {{ $_.SID -eq $x.SID.Value }} | ForEach-Object {{ try {{ Remove-CimInstance -InputObject $_ -EA Stop }} catch {{ }} }} }}
  if($x){{ Remove-LocalUser -SID $x.SID; Remove-ItemProperty -Path '{HIDE_KEY}' -Name $u -EA SilentlyContinue }}
  for($i = 0; $i -lt 5 -and (Test-Path -LiteralPath $d); $i++){{
    Remove-Item -LiteralPath $d -Recurse -Force -EA SilentlyContinue
    if(Test-Path -LiteralPath $d){{
      # Droits refusés (dossier de profil protégé, propriétaire = l'ancien compte) : on prend la propriété puis on ouvre les droits.
      & takeown.exe /F $d /R /D O /A 2>&1 | Out-Null
      & icacls.exe $d /grant '*S-1-5-32-544:(OI)(CI)F' /T /C /Q 2>&1 | Out-Null
      Remove-Item -LiteralPath $d -Recurse -Force -EA SilentlyContinue
    }}
    if(Test-Path -LiteralPath $d){{ Start-Sleep -Seconds 2 }}
  }}
  if(Test-Path -LiteralPath $d){{
    $e = ''; try {{ Remove-Item -LiteralPath $d -Recurse -Force -EA Stop }} catch {{ $e = $_.Exception.Message }}
    throw "Profil non supprimé ($d) : des fichiers sont encore utilisés. Dernière erreur : $e"
  }}
}}"#)
}

pub fn create() -> Result<(), String> { ps(&create_script()).map(|_| ()) }
pub fn remove() -> Result<(), String> { ps(&remove_script()).map(|_| ()) }

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn la_creation_ne_touche_pas_un_compte_existant_et_utilise_le_sid_des_administrateurs() {
        let s = create_script();
        assert!(s.contains("existe déjà") && s.contains("S-1-5-32-544") && s.contains(MARK));
        assert!(!s.contains("Write-Output") && !s.contains("Write-Host")); // le mot de passe n'est jamais affiché
        assert!(s.contains("$p = $null"));
        // `Get-LocalGroup … | Add-LocalGroupMember` échoue (« jeu de paramètres ne peut pas être résolu ») : forme par SID obligatoire
        assert!(s.contains("Add-LocalGroupMember -SID 'S-1-5-32-544' -Member $u") && !s.contains("Get-LocalGroup"));
    }
    #[test]
    fn la_description_respecte_la_limite_de_windows() {
        assert!(DESCRIPTION.chars().count() <= 48, "{} caractères", DESCRIPTION.chars().count());
        assert!(DESCRIPTION.starts_with(MARK)); // la suppression se repère à ce début de description
        assert!(create_script().contains(&format!("-Description '{DESCRIPTION}'")));
    }
    #[test]
    fn la_suppression_ne_vise_que_le_compte_marque() {
        let s = remove_script();
        assert!(s.contains("-notlike 'Compte temporaire Escale*'") && s.contains("Remove-LocalUser -SID"));
        // le profil est supprimé même si le compte n'existe plus (reprise après un échec) ; l'échec n'est jamais muet
        assert!(s.contains("Test-Path -LiteralPath $d") && s.contains("throw \"Profil non supprimé"));
        assert!(s.contains("Stop-Process") && s.contains("reg.exe unload"));
        assert!(s.contains("takeown.exe") && s.contains("S-1-5-32-544")); // dossier protégé : propriété puis droits
        assert!(!s.contains("-Name 'Administrateur"));
    }
}
