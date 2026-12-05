const { invoke } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const $ = (id) => document.getElementById(id);
const views = ["v-form", "v-wait", "v-live", "v-end"];
const show = (v) => views.forEach((x) => ($(x).hidden = x !== v));
function setStatus(kind, text) {   // off = rouge, busy = orange, on = vert
  $("status").className = "status " + kind;
  $("status-text").textContent = text;
}
invoke("app_info").then((i) => { $("ver").textContent = "Escale " + i.version; }).catch(() => {});
$("repo").addEventListener("click", (e) => { e.preventDefault(); invoke("open_repo"); });
let endsAt = 0, timer = null;

function tick() {
  const left = Math.max(0, Math.floor((endsAt - Date.now()) / 1000));
  const p = (n) => String(n).padStart(2, "0");
  $("count").textContent = `Temps restant : ${p(Math.floor(left / 3600))}:${p(Math.floor((left % 3600) / 60))}:${p(left % 60)}`;
}
function ended(msg) {
  clearInterval(timer);
  $("endmsg").textContent = msg;
  setStatus("off", "Non connecté");
  show("v-end");
}

listen("progress", (e) => { $("progress").textContent = e.payload; });
listen("ended", (e) => ended(e.payload));

$("go").addEventListener("click", async () => {
  $("err").hidden = true;
  const code = $("code").value.trim();
  if (!code) { $("err").textContent = "Saisissez le code à 6 chiffres."; $("err").hidden = false; return; }
  show("v-wait");
  setStatus("busy", "Connexion…");
  try {
    const info = await invoke("start_session", { code });
    $("code").value = "";
    if (info.code) {            // code à 6 chiffres : le technicien le connaît déjà, rien à lui dicter
      $("live-intro").textContent = "Le technicien Arobase peut se connecter. Code de session :";
      $("live-code").textContent = info.code; $("live-code").hidden = false; $("name").hidden = true;
    } else {                    // clé directe (tests) : afficher le nom du poste
      $("live-intro").textContent = "Session active. Donnez ce nom au technicien :";
      $("name").textContent = info.name; $("name").hidden = false; $("live-code").hidden = true;
    }
    endsAt = info.ends_at_ms;
    tick(); timer = setInterval(tick, 1000);
    show("v-live");
    setStatus("on", "Connecté");
  } catch (err) {
    $("err").textContent = String(err);
    $("err").hidden = false;
    show("v-form");
    setStatus("off", "Non connecté");
  }
});
$("name").addEventListener("click", () => navigator.clipboard && navigator.clipboard.writeText($("name").textContent));
$("stop").addEventListener("click", async () => {
  $("stop").disabled = true;
  $("progress").textContent = "Fin de la session et nettoyage de votre poste…";
  show("v-wait");
  await invoke("end_session");
});
$("quit").addEventListener("click", () => invoke("quit"));
