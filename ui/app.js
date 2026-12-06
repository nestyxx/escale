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
let actTimer = null, actNext = null, actCount = 0;
// Texte long : réduit à quelques lignes avec « … (+N lignes) », un clic montre tout. Pas de défilement dans le défilement.
const MAXL = 8, MAXC = 700;
function collapse(d) {
  const full = d.textContent, lines = full.split("\n");
  if (lines.length <= MAXL && full.length <= MAXC) return;
  let short = lines.slice(0, MAXL).join("\n"); if (short.length > MAXC) short = short.slice(0, MAXC);
  const hidden = lines.length > MAXL ? (lines.length - MAXL) + " lignes" : (full.length - short.length) + " caractères";
  const more = document.createElement("div"); more.className = "more";
  const render = (open) => { d.textContent = open ? full : short; more.textContent = open ? "▴ réduire" : "… (+" + hidden + ") cliquer pour tout voir"; d.append(more); d.dataset.open = open ? "1" : ""; };
  d.classList.add("cut"); render(false);
  d.addEventListener("click", () => { if (!window.getSelection().toString()) render(!d.dataset.open); });
}
function addAct(l) {
  let r; try { r = JSON.parse(l); } catch { return; }
  const box = $("act");
  const empty = box.querySelector(".actempty"); if (empty) empty.remove();
  const d = document.createElement("div");
  if (r.k === "cmd") {
    d.className = "c"; actCount++; $("actn").textContent = "(" + actCount + ")";
    const t = document.createElement("span"); t.className = "t"; t.textContent = r.t; d.append(t, document.createTextNode(r.x));
  } else if (r.k === "xfer") {
    d.className = "c"; actCount++; $("actn").textContent = "(" + actCount + ")";
    const t = document.createElement("span"); t.className = "t"; t.textContent = r.t; d.append(t, document.createTextNode("Transfert de fichier : " + r.x));
  } else if (r.k === "shell") {
    d.className = "c"; actCount++; $("actn").textContent = "(" + actCount + ")";
    const t = document.createElement("span"); t.className = "t"; t.textContent = r.t; d.append(t, document.createTextNode("Session interactive ouverte"));
  } else if (r.k === "out") { d.className = "o"; d.textContent = r.x; }
  else if (r.k === "end") { d.className = "e"; d.textContent = "Terminé (code " + r.x + ")" + (r.d !== undefined ? " · " + r.d + " s" : ""); if (String(r.x) !== "0") { d.classList.add("bad"); d.textContent += " : la commande a échoué, voir C:\\escale-log.txt"; } }
  else { return; }
  if (d.className === "c" || d.className === "o") collapse(d);
  box.appendChild(d);
  box.scrollTop = box.scrollHeight;
}
async function pollAct() {
  try {
    const a = await invoke("activity", { from: actNext });
    actNext = a.next;
    a.lines.forEach(addAct);
  } catch {}
}
function startAct() { actNext = null; actCount = 0; $("side").hidden = false; invoke("resize_window", { width: 900, height: 600 }); pollAct(); actTimer = setInterval(pollAct, 1000); }
function ended(msg) {
  clearInterval(timer); clearInterval(actTimer);
  $("side").hidden = true; invoke("resize_window", { width: 400, height: 430 });
  $("endmsg").textContent = msg;
  setStatus("off", "Non connecté");
  show("v-end");
}

listen("progress", (e) => { $("progress").textContent = e.payload; });
listen("ended", (e) => ended(e.payload));
listen("warning", (e) => addWarn(e.payload));
function addWarn(t) { const w = $("live-warn"); const cur = w.hidden ? [] : w.textContent.split("\n"); if (!cur.includes(t)) cur.push(t); w.textContent = cur.join("\n"); w.style.whiteSpace = "pre-line"; w.hidden = false; }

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
    $("live-warn").hidden = true; $("live-warn").textContent = "";
    if (info.notice) addWarn(info.notice);
    show("v-live");
    setStatus("on", "Connecté");
    startAct();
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
