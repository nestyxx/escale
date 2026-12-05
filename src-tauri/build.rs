use std::{env, fs, path::PathBuf};

// Manifeste : droits administrateur demandés au lancement (UAC), comme Fixit.
const MANIFEST: &str = r#"<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">
  <dependency><dependentAssembly>
    <assemblyIdentity type="win32" name="Microsoft.Windows.Common-Controls" version="6.0.0.0" processorArchitecture="*" publicKeyToken="6595b64144ccf1df" language="*"/>
  </dependentAssembly></dependency>
  <trustInfo xmlns="urn:schemas-microsoft-com:asm.v3"><security><requestedPrivileges>
    <requestedExecutionLevel level="requireAdministrator" uiAccess="false"/>
  </requestedPrivileges></security></trustInfo>
</assembly>"#;

fn main() {
    // Clé PUBLIQUE SSH intégrée à l'exe : variable ESCALE_PUBKEY_FILE, sinon ../escale.pub (ignoré par git).
    println!("cargo:rerun-if-env-changed=ESCALE_PUBKEY_FILE");
    let path = env::var("ESCALE_PUBKEY_FILE").map(PathBuf::from).unwrap_or_else(|_| PathBuf::from("../escale.pub"));
    println!("cargo:rerun-if-changed={}", path.display());
    let key = fs::read_to_string(&path).unwrap_or_default();
    if key.contains("PRIVATE KEY") {
        panic!("{} contient une clé PRIVÉE : refusé. Fournissez la clé publique (.pub).", path.display());
    }
    // Adresse du broker (code à 6 chiffres) : ESCALE_BROKER_URL au moment de la compilation (https://…/escale).
    println!("cargo:rerun-if-env-changed=ESCALE_BROKER_URL");
    println!("cargo:rustc-env=ESCALE_BROKER_URL={}", env::var("ESCALE_BROKER_URL").unwrap_or_default());
    let first = key.lines().find(|l| !l.trim().is_empty()).unwrap_or("").trim().to_string();
    println!("cargo:rustc-env=ESCALE_PUBKEY={}", first);

    // Droits admin seulement en release (sinon `cargo test` ne peut pas lancer le binaire de test).
    let release = env::var("PROFILE").map(|p| p == "release").unwrap_or(false);
    let attrs = if release {
        tauri_build::Attributes::new().windows_attributes(tauri_build::WindowsAttributes::new().app_manifest(MANIFEST))
    } else {
        tauri_build::Attributes::new()
    };
    tauri_build::try_build(attrs).expect("tauri-build");
}
