// app.js - GUI fuer rut-agent, spricht ausschliesslich mit dem
// lokalen CGI-Backend (cgi-bin/rut-agent-api, gleicher Origin). Keine
// direkte MQTT-Verbindung vom Browser aus: Schreiben nur ueber einen
// serverseitig validierten Pfad. Reines Vanilla-JS, kein Build-Schritt,
// keine CDN-Abhaengigkeit
// (muss auch ohne Internetzugang am Fahrzeug funktionieren).

// Absoluter Pfad, nicht relativ zu /rut-agent/ - das CGI-Skript liegt
// unter der Server-Wurzel in /cgi-bin/, wie bei uhttpd/OpenWrt ueblich
// (gefunden im Browser-Test: ein relativer Pfad loeste faelschlich zu
// /rut-agent/cgi-bin/... auf und lief in ein 404).
const API = "/cgi-bin/rut-agent-api";
const SID_KEY = "rut-agent-sid";
const SID_EXPIRES_KEY = "rut-agent-sid-expires-at";
const STATUS_POLL_MS = 5000;
// Wie lange vor dem echten ubus-Session-Ablauf die Warnung erscheint -
// bei 5s-Polling reichen 2 Minuten Vorlauf locker, ohne staendig zu warnen.
const SESSION_WARNING_LEAD_S = 120;

function getSid() {
  try { return sessionStorage.getItem(SID_KEY) || ""; } catch { return ""; }
}
// $2 = Sitzungsdauer in Sekunden (vom Login-Response, siehe tryLogin) -
// optional, damit setSid(sid) allein (z.B. falls der Server mal kein
// "timeout" mitschickt) nicht crasht, nur die Ablauf-Warnung ausbleibt.
function setSid(s, expiresInS) {
  try {
    sessionStorage.setItem(SID_KEY, s);
    if (expiresInS) sessionStorage.setItem(SID_EXPIRES_KEY, String(Date.now() + expiresInS * 1000));
  } catch { /* privater Modus etc. - Session lebt dann nur im Speicher */ }
}
function clearSid() {
  try {
    sessionStorage.removeItem(SID_KEY);
    sessionStorage.removeItem(SID_EXPIRES_KEY);
  } catch { /* siehe oben */ }
}
function getSidExpiresAt() {
  try {
    const v = sessionStorage.getItem(SID_EXPIRES_KEY);
    return v ? Number(v) : null;
  } catch { return null; }
}

// sessionStorage statt localStorage: die ubus-Session (sid) ist an eine
// echte RUT-Anmeldung gebunden und laeuft nach ~30min ab (siehe
// ubus_login() timeout in common.sh) - sie soll nicht unbegrenzt im
// Browser liegen bleiben wie das fruehere statische GUI_TOKEN.
//
// sid geht per POST-Body, NICHT mehr als GET-Query-String-Parameter -
// vorher landete die Sitzungs-ID bei jedem Status-Poll (alle 5s) in der
// URL, damit potenziell im Browser-Verlauf/DevTools/Erweiterungen
// sichtbar. Ein per-Request-Header
// waere die naheliegendere Loesung gewesen - live am Geraet aber
// widerlegt: diese uhttpd-Instanz reicht CGI-Skripten NUR eine feste
// Handvoll Standard-Header durch (Accept/Host/User-Agent/Cookie/
// Content-*), keine beliebigen Custom-Header wie X-Agent-Session (per
// Diagnose-CGI-Skript mit 'env | grep HTTP_' bestaetigt - der
// entsprechende HTTP_X_AGENT_SESSION-Code in rut-agent-api war
// faktisch totes Backend-Coder, kam nie an). POST-Body kommt dagegen
// nachweislich an (rut-agent-api's params="${QUERY_STRING}&${post_body}"
// fasst beides ohnehin schon zusammen) - apiGet() nutzt daher trotz des
// Namens intern denselben POST-Mechanismus wie apiPost() (der Name
// bleibt fuer die Lesbarkeit an den Call-Sites: liest nur Daten,
// aendert nichts serverseitig).
async function apiGet(action, extra = {}) {
  return apiPost(action, extra);
}

async function apiPost(action, extra = {}) {
  const usp = new URLSearchParams({ action, sid: getSid(), ...extra });
  const res = await fetch(API, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: usp.toString(),
  });
  return res.json();
}

function topicKey(topic) {
  return topic.replaceAll("/", "_");
}

function setText(id, value) {
  const el = document.getElementById(id);
  if (el) el.textContent = value == null || value === "" ? "--" : value;
}

// Wie setText, faerbt den Wert aber zusaetzlich ueber .status-ok/.status-bad
// (siehe style.css) - "good" ist z.B. "Online"/"Verbunden", alles andere
// (z.B. "Offline"/"Getrennt") wird rot.
function setStatusText(id, value, good) {
  const el = document.getElementById(id);
  if (!el) return;
  el.textContent = value == null || value === "" ? "--" : value;
  el.classList.remove("status-ok", "status-bad", "status-warn", "status-muted");
  el.classList.add(value == null || value === "" ? "status-muted" : (good ? "status-ok" : "status-bad"));
}

// RSSI-Schwellwerte (dBm, cellular) - gaengige 5-Stufen-Skala (analog zu
// der, die z.B. viele Netzwerk-Tools/Router-Hersteller fuer RSSI
// verwenden): >= -70 exzellent, -70..-80 gut, -80..-90 brauchbar,
// -90..-100 schlecht/instabil, < -100 praktisch kein Signal. Live an
// diesem Fahrzeug beobachtete Werte lagen bei -68..-74 (excellent/good-
// Grenzbereich) - mit nur 3 Stufen (vorherige Version) landete das immer
// pauschal in "ok" und zeigte keine Bewegung. "level" wird auch fuer die
// dBm->Prozent-Skalierung der Sparkline verwendet.
function signalLevel(dbm) {
  if (dbm == null) return null;
  if (dbm >= -70) return "excellent";
  if (dbm >= -80) return "good";
  if (dbm >= -90) return "fair";
  if (dbm >= -100) return "poor";
  return "none";
}
function signalPct(dbm) {
  if (dbm == null) return null;
  // -110 dBm (0%) .. -50 dBm (100%) - ueblicher RSSI-Spannbereich.
  return Math.max(0, Math.min(100, Math.round(((dbm + 110) / 60) * 100)));
}

function tempPct(celsius) {
  if (celsius == null) return null;
  // 20°C (0%) .. 70°C (100%) - ueblicher Betriebsbereich des
  // Quectel-Moduls (siehe get_temperature_c()-Kommentar in
  // rut-agent.sh), nur fuer die Sparkline-Skalierung, keine
  // Warnschwelle.
  return Math.max(0, Math.min(100, Math.round(((celsius - 20) / 50) * 100)));
}
const SIGNAL_CLASSES = ["signal-excellent", "signal-good", "signal-fair", "signal-poor", "signal-none", "status-muted"];
function setSignalText(id, dbm) {
  const el = document.getElementById(id);
  if (!el) return;
  el.textContent = dbm != null ? `${dbm} dBm` : "--";
  const level = signalLevel(dbm);
  el.classList.remove(...SIGNAL_CLASSES);
  el.classList.add(level == null ? "status-muted" : `signal-${level}`);
}

// service/router/firmware_update: {"checked":bool,"checked_at":ts,
// "current_version":"...","update_available":bool,"latest_version":"...",
// "stable_update_available":bool,"latest_stable_version":"..."} - siehe
// rut-agent.sh's publish_firmware_update() (liest nur RutOS' eigenen
// rut_fota-Cache, prueft selbst nichts). "warn" (nicht "bad") fuer ein
// verfuegbares Update - das ist eine Information, kein Fehlerzustand.
function renderFirmwareUpdate(fw) {
  const rows = ["fw-current-text", "fw-stable-text", "fw-update-text"].map((id) => document.getElementById(id));
  if (rows.some((el) => !el)) return;
  const set = (el, text, cls) => {
    el.classList.remove("status-ok", "status-bad", "status-warn", "status-muted");
    el.textContent = text;
    el.classList.add(cls);
  };
  const [cur, stable, latest] = rows;
  if (!fw || !fw.checked) {
    set(cur, fw && fw.current_version ? fw.current_version : "--", "status-muted");
    set(stable, "Noch nicht geprüft (RutOS)", "status-muted");
    set(latest, "Noch nicht geprüft (RutOS)", "status-muted");
    return;
  }
  set(cur, fw.current_version || "--", "status-muted");
  // latest kann gleich stable sein (oder aelter wirken, wenn man schon
  // auf stable ist) - "update_available" kommt unabhaengig fuer beide
  // Kanaele aus rut_fota get_info (fw bzw. fw_stable).
  if (fw.stable_update_available) set(stable, `Update verfügbar: ${fw.latest_stable_version}`, "status-warn");
  else set(stable, "Aktuell", "status-ok");
  if (fw.update_available) set(latest, `Update verfügbar: ${fw.latest_version}`, "status-warn");
  else set(latest, "Aktuell", "status-ok");
}

function formatDuration(seconds) {
  if (seconds == null) return null;
  const d = Math.floor(seconds / 86400);
  const h = Math.floor((seconds % 86400) / 3600);
  const m = Math.floor((seconds % 3600) / 60);
  if (d > 0) return `${d}d ${h}h`;
  if (h > 0) return `${h}h ${m}m`;
  if (m > 0) return `${m}m`;
  return `${Math.floor(seconds)}s`;
}

function formatBytes(n) {
  if (n == null) return null;
  const units = ["B", "KB", "MB", "GB"];
  let i = 0;
  let v = n;
  while (v >= 1024 && i < units.length - 1) { v /= 1024; i++; }
  return `${v.toFixed(i === 0 ? 0 : 1)} ${units[i]}`;
}

// ---------------------------------------------------------------------------
// Login
// ---------------------------------------------------------------------------
const loginOverlay = document.getElementById("login");
const appRoot = document.getElementById("app");

async function tryLogin(username, password) {
  const usp = new URLSearchParams({ action: "login", username, password });
  let data;
  try {
    const res = await fetch(API, {
      method: "POST",
      headers: { "Content-Type": "application/x-www-form-urlencoded" },
      body: usp.toString(),
    });
    data = await res.json();
  } catch {
    document.getElementById("login-error").textContent = "Router nicht erreichbar.";
    return false;
  }
  if (!data || data.error || !data.sid) {
    clearSid();
    document.getElementById("login-error").textContent = (data && data.error) || "Anmeldung fehlgeschlagen.";
    return false;
  }
  setSid(data.sid, data.timeout);
  document.getElementById("login-error").textContent = "";
  document.getElementById("session-warning").classList.add("hidden");
  loginOverlay.classList.add("hidden");
  appRoot.classList.remove("hidden");
  startPolling();
  return true;
}

document.getElementById("login-btn").addEventListener("click", () => {
  const user = document.getElementById("login-user").value.trim();
  const pass = document.getElementById("login-pass").value;
  if (user) tryLogin(user, pass);
});
["login-user", "login-pass"].forEach((id) => {
  document.getElementById(id).addEventListener("keydown", (e) => {
    if (e.key === "Enter") document.getElementById("login-btn").click();
  });
});

document.getElementById("btn-logout").addEventListener("click", () => {
  // Sitzung auch auf dem Router beenden. apiPost liest die sid sofort,
  // daher vor clearSid(); offline wird trotzdem lokal abgemeldet.
  apiPost("logout").catch(() => {});
  clearSid();
  stopPolling();
  appRoot.classList.add("hidden");
  loginOverlay.classList.remove("hidden");
  document.getElementById("login-pass").value = "";
  document.getElementById("session-warning").classList.add("hidden");
});

// ---------------------------------------------------------------------------
// Tabs
// ---------------------------------------------------------------------------
document.querySelectorAll(".tab-btn").forEach((btn) => {
  btn.addEventListener("click", () => {
    document.querySelectorAll(".tab-btn").forEach((b) => b.classList.remove("active"));
    document.querySelectorAll(".tab-panel").forEach((p) => p.classList.remove("active"));
    btn.classList.add("active");
    document.getElementById(`tab-${btn.dataset.tab}`).classList.add("active");
    if (btn.dataset.tab === "admin") { loadConfig(); loadLogs(); }
  });
});

// ---------------------------------------------------------------------------
// Status-Polling
// ---------------------------------------------------------------------------
let pollTimer = null;
let controlsBound = false;

function startPolling() {
  refreshStatus();
  pollTimer = setInterval(refreshStatus, STATUS_POLL_MS);
}
function stopPolling() {
  if (pollTimer) clearInterval(pollTimer);
  pollTimer = null;
}

// Rein clientseitige Vorwarnung, bevor die echte ubus-Session (Server)
// ablaeuft - vergleicht nur die beim Login gemerkte Ablaufzeit gegen die
// Browser-Uhr, fragt den Server dafuer nicht extra ab. Kann daher bei
// starker Uhr-Abweichung ungenau sein (seltener Fall) - der eigentliche
// Schutz bleibt ohnehin refreshStatus()' Fehlerpfad unten, der bei einer
// tatsaechlich abgelaufenen Sitzung zuverlaessig zum Login zurueckfuehrt.
function checkSessionExpiry() {
  const el = document.getElementById("session-warning");
  if (!el) return;
  const expiresAt = getSidExpiresAt();
  if (!expiresAt) { el.classList.add("hidden"); return; }
  const remainingS = Math.round((expiresAt - Date.now()) / 1000);
  if (remainingS > 0 && remainingS <= SESSION_WARNING_LEAD_S) {
    el.textContent = `Sitzung läuft in ${formatDuration(remainingS)} ab - bitte Änderungen sichern und danach erneut anmelden.`;
    el.classList.remove("hidden");
  } else {
    el.classList.add("hidden");
  }
}

async function refreshStatus() {
  checkSessionExpiry();
  let data;
  try {
    data = await apiGet("status");
  } catch {
    setBadge("bad", "nicht erreichbar");
    return;
  }
  if (data.error) {
    // Sitzung abgelaufen (RUT-ubus-Session, ~30min) oder ungueltig -
    // zurueck zum Login.
    clearSid();
    stopPolling();
    appRoot.classList.add("hidden");
    loginOverlay.classList.remove("hidden");
    document.getElementById("login-error").textContent = data.error;
    document.getElementById("session-warning").classList.add("hidden");
    return;
  }
  renderStatus(data);
}

function setBadge(cls, text) {
  const el = document.getElementById("agent-badge");
  el.className = `badge ${cls}`;
  el.textContent = text;
}

function renderStatus(data) {
  const topics = data.topics || {};

  if (data.agent_running) {
    setBadge("ok", "Dienst läuft");
  } else {
    setBadge("bad", "Dienst reagiert nicht");
  }
  document.getElementById("agent-down-hint").classList.toggle("hidden", !!data.agent_running);
  setText("agent-status-text", data.agent_running ? "läuft" : "reagiert nicht");
  setText("agent-age", `${data.heartbeat_age_s ?? "?"}s`);
  const agentConfig = topics[topicKey("service/router/agent_config")];
  setText("agent-version", agentConfig ? agentConfig.version : null);
  setText("agent-start-count", agentConfig ? agentConfig.start_count : null);
  renderFirmwareUpdate(topics[topicKey("service/router/firmware_update")]);

  const system = topics[topicKey("service/router/system")];
  if (system) {
    setSignalText("v-signal", system.signal_dbm);
    setText("v-temp", system.temperature_c != null ? `${system.temperature_c} °C` : null);
    setText("v-uptime", formatDuration(system.uptime_s));
    setText("v-hostname", system.hostname);
  }
  renderSparklineFromHistory(
    "signal",
    topics[topicKey("service/router/signal_history")],
    (h) => signalPct(h.signal_dbm)
  );
  renderSparklineFromHistory(
    "temp",
    topics[topicKey("service/router/temperature_history")],
    (h) => tempPct(h.temperature_c)
  );

  renderEventsTimeline(topics);

  renderGps(topics[topicKey("service/router/gps")]);
  renderResources(
    topics[topicKey("service/router/resources")],
    topics[topicKey("service/router/resources_history")]
  );
  renderQuota(topics[topicKey("service/router/data_quota")]);
  renderMultiwan(topics[topicKey("service/router/multiwan")]);
  renderMultiwanHistory(topics[topicKey("service/router/multiwan_history")]);
  renderWifiClients(topics[topicKey("service/router/wifi_clients")]);
  renderWifiClientHistory(topics[topicKey("service/router/wifi_clients_history")]);
  renderWifiStaticHosts(topics[topicKey("service/router/wifi_clients")]);
  renderSpeedtest(topics[topicKey("service/router/speedtest")]);

  const internet = topics[topicKey("service/router/internet_status")];
  if (internet) {
    setStatusText("v-ipv4status", internet.ipv4_status, internet.ipv4_status === "Online");
    setStatusText("v-ipv6status", internet.ipv6_status, internet.ipv6_status === "Online");
    setStatusText("v-dnsstatus", internet.dns_status, internet.dns_status === "Online");
  }

  const identity = topics[topicKey("service/router/identity")];
  if (identity) {
    setText("v-operator", identity.operator);
    setText("v-provider", identity.provider);
    setText("v-nettype", identity.network_type);
    setText("v-reginfo", identity.network_reg_info);
    setText("v-serial", identity.serial_number);
    setText("v-imei", identity.imei);
    setText("v-mac", identity.mac_address);
  }

  const mobile = topics[topicKey("service/router/mobile_connection")];
  if (mobile) {
    setStatusText("v-mobileconnected", mobile.connected ? "Verbunden" : "Getrennt", mobile.connected);
    setText("v-netmode", mobile.net_mode);
    setText("v-band", mobile.band);
    const parts = [mobile.rsrp, mobile.rsrq, mobile.sinr].map((v) => (v == null ? "--" : v));
    setText("v-rsrp", `${parts[0]} / ${parts[1]} / ${parts[2]} dB`);
  }

  const activeSim = topics[topicKey("service/router/active_sim")];
  if (activeSim != null) {
    setText("v-activesim", `SIM ${activeSim}`);
    if (!document.activeElement || document.activeElement.id !== "sel-sim") {
      document.getElementById("sel-sim").value = String(activeSim);
    }
  }

  renderDataUsage(topics[topicKey("service/router/data_usage")]);

  renderWireguard(topics[topicKey("service/router/wireguard/status")]);
  renderWireguardTrafficHistory(topics[topicKey("service/router/wireguard_history")]);

  const wifiState = topics[topicKey("service/router/wifi_state")];
  const wifi24State = topics[topicKey("service/router/wifi24_state")];
  const wifi5State = topics[topicKey("service/router/wifi5_state")];
  const mobileDataState = topics[topicKey("service/router/mobile_data_state")];
  setSwitchIfIdle("sw-wifi", wifiState);
  setSwitchIfIdle("sw-wifi24", wifi24State);
  setSwitchIfIdle("sw-wifi5", wifi5State);
  setSwitchIfIdle("sw-mobiledata", mobileDataState);

  if (!controlsBound) bindControls();
}

// Ueberschreibt eine Checkbox nur, wenn sie gerade nicht durch den
// Nutzer selbst bedient wird (pending-Flag, siehe bindControls) - sonst
// wuerde der naechste Poll-Tick einen gerade angeklickten Schalter
// zurueckspringen lassen, bevor die eigene Aenderung im Cache ankam.
function setSwitchIfIdle(id, value) {
  const el = document.getElementById(id);
  if (!el || el.dataset.pending === "1") return;
  el.checked = String(value) === "1";
}

function renderWireguard(status) {
  if (!status) {
    setStatusText("wg-status", null);
    setText("wg-peercount", null);
    setText("wg-rxtx", null);
    document.getElementById("wg-peers").innerHTML = "";
    return;
  }
  setStatusText("wg-status", status.connected ? "Verbunden" : "Getrennt", status.connected);
  setText("wg-peercount", status.peer_count);
  setText("wg-rxtx", status.transfer_rx != null ? `↓ ${formatBytes(status.transfer_rx)} / ↑ ${formatBytes(status.transfer_tx)}` : null);
  // Endpoint/Handshake stehen nur noch pro Peer unten in der Liste (nicht
  // mehr hier oben dupliziert) - bei mehreren Peers war das Top-Level-Feld
  // ohnehin nur der "erste" Peer (primary_line im Daemon), also potenziell
  // irrefuehrend; bei nur einem Peer schlicht redundant.

  const list = document.getElementById("wg-peers");
  list.innerHTML = "";
  (status.peers || []).forEach((peer) => {
    const row = document.createElement("div");
    row.className = "peer";
    const dot = peer.connected ? "on" : "off";
    // Interface-Name (z.B. "Home") statt Public Key - deutlich lesbarer,
    // kommt schon vom Daemon (peer.interface, aus 'wg show all dump's
    // erster Spalte).
    const label = peer.interface || (peer.public_key || "").slice(0, 12) + "…";
    // "verbunden seit": WireGuard selbst kennt keinen Verbindungsbeginn
    // (UDP, nur Handshakes) - connected_since_ts kommt vom Daemon
    // (wg_connected_since.py), der sich das selbst seit dem ersten
    // "connected" fuer diesen Peer merkt (siehe dort). Dauer relativ zu
    // router_time (Router-Uhrzeit), nicht zur Browser-Uhrzeit.
    // Zusaetzlich weiterhin "letzter Handshake" (Keepalive-Frische, alle
    // ~25s/keepalive-Intervall) - eigene Information, keine Redundanz zur
    // Verbindungsdauer, war vorher fälschlich beim Entfernen des oberen
    // Feldes mit rausgeflogen.
    const hsAgo = peer.seconds_since_handshake != null ? `letzter Handshake vor ${formatDuration(peer.seconds_since_handshake)}` : null;
    let sub = "Nie verbunden";
    if (peer.connected && peer.connected_since_ts != null) {
      sub = `Verbunden seit ${formatDuration(status.router_time - peer.connected_since_ts)}`;
      if (hsAgo) sub += ` · ${hsAgo}`;
    } else if (!peer.connected && hsAgo) {
      sub = `Getrennt (${hsAgo})`;
    }
    row.innerHTML = `<div class="peer-row"><span><span class="dot ${dot}"></span>${label}</span><span>${peer.endpoint || "--"}</span></div><div class="peer-sub">${sub}</div>`;
    list.appendChild(row);
  });
}

// Alle Zeitraeume, die service/router/data_usage liefert (siehe
// sim_usage_json()/lifetime_usage_json() im Daemon) - "24h" ist eine
// Naeherung auf "today" (siehe Hinweistext im HTML), "lifetime" die
// Gesamtsumme seit der letzten Zuruecksetzung der Router-internen
// Statistik (ubus mdcollect get_raw_total, keine Zeitbegrenzung).
const USAGE_PERIODS = [
  ["today", "Heute"],
  ["24h", "Letzte 24h"],
  ["week", "Diese Woche"],
  ["last_week", "Letzte Woche"],
  ["month", "Dieser Monat"],
  ["last_month", "Letzter Monat"],
  ["lifetime", "Insgesamt"],
];

// SIM-Auswahl fuer die Tabelle ist reine Anzeigesache (kein Server-Zustand,
// kein "sel-sim"-Bezug - das ist die aktive SIM fuers Schalten, hier geht
// es nur darum, welche SIM-Spalte man sich ansehen will) - deshalb lokal
// gehalten und sofort neu gerendert, ohne auf den naechsten Poll zu warten.
let lastDataUsage = null;
let selectedUsageSim = "1";

document.querySelectorAll("#usage-sim-toggle .pill").forEach((btn) => {
  btn.addEventListener("click", () => {
    document.querySelectorAll("#usage-sim-toggle .pill").forEach((b) => b.classList.remove("active"));
    btn.classList.add("active");
    selectedUsageSim = btn.dataset.sim;
    renderUsageTable();
  });
});

function renderDataUsage(dataUsage) {
  lastDataUsage = dataUsage;
  renderUsageTable();
}

function renderUsageTable() {
  const body = document.getElementById("usage-table-body");
  if (!lastDataUsage) {
    body.innerHTML = `<tr><td colspan="4">keine Daten (noch kein Poll-Zyklus oder ubus/mdcollect nicht erreichbar)</td></tr>`;
    return;
  }
  const sim = lastDataUsage[`sim${selectedUsageSim}`];
  body.innerHTML = USAGE_PERIODS.map(([key, label]) => `<tr><td>${label}</td>${usageCells(sim && sim[key])}</tr>`).join("");
}

function usageCells(period) {
  if (!period || period.rx_bytes == null || period.tx_bytes == null) {
    return `<td>--</td><td>--</td><td>--</td>`;
  }
  const total = period.rx_bytes + period.tx_bytes;
  return `<td>${formatBytes(period.rx_bytes)}</td><td>${formatBytes(period.tx_bytes)}</td><td>${formatBytes(total)}</td>`;
}

// service/router/gps: nur {"fix":false} wenn (noch) kein GPS-Fix vorliegt
// (siehe publish_gps() im Daemon) - Kartenlink nur bei echtem Fix zeigen,
// sonst wuerden veraltete/ungueltige Koordinaten verlinkt.
//
// "fix_mode" (NMEA-GSA-Konvention, 2=2D/3=3D) zeigt statt eines
// generischen "aktiv" die tatsaechliche Fix-Praezision an - ein 2D-Fix
// (keine Hoehe/nur grobe Position) ist eine andere Guete als ein
// 3D-Fix, daher status-warn statt status-ok fuer 2D.
function renderGps(gps) {
  const mapLink = document.getElementById("gps-map-link");
  const fixEl = document.getElementById("gps-fix");
  if (!gps || !gps.fix) {
    setStatusText("gps-fix", gps ? "kein Fix" : null, false);
    setText("gps-position", null);
    setText("gps-altitude", null);
    setText("gps-speed", null);
    setText("gps-heading", null);
    setText("gps-satellites", gps ? gps.satellites : null);
    mapLink.classList.add("hidden");
    return;
  }
  if (fixEl) {
    const label = gps.fix_mode === 3 ? "3D-Fix" : gps.fix_mode === 2 ? "2D-Fix" : "Fix";
    fixEl.textContent = label;
    fixEl.classList.remove("status-ok", "status-bad", "status-warn", "status-muted");
    fixEl.classList.add(gps.fix_mode === 2 ? "status-warn" : "status-ok");
  }
  setText("gps-position", `${gps.latitude.toFixed(5)}, ${gps.longitude.toFixed(5)}`);
  setText("gps-altitude", gps.altitude_m != null ? `${Math.round(gps.altitude_m)} m` : null);
  setText("gps-speed", gps.speed_kmh != null ? `${gps.speed_kmh} km/h` : null);
  setText("gps-heading", gps.heading != null ? `${Math.round(gps.heading)}°` : null);
  setText("gps-satellites", gps.satellites);
  mapLink.href = `https://www.openstreetmap.org/?mlat=${gps.latitude}&mlon=${gps.longitude}#map=15/${gps.latitude}/${gps.longitude}`;
  mapLink.classList.remove("hidden");
}

// Sparkline-Verlauf fuer die 5 Auslastungs-Balken kommt jetzt aus
// service/router/resources_history (vom Daemon als Ringpuffer gepflegt,
// siehe resources_status.py) statt aus einem im Browser gesammelten
// Array - laeuft also mit dem Daemon durch und zeigt beim Oeffnen des
// GUI sofort den bisherigen Verlauf, auch wenn vorher kein Tab offen war.
function renderSparklineFromHistory(key, hist, valueFn) {
  const svg = document.getElementById(`res-${key}-spark`);
  const poly = svg && svg.querySelector("polyline");
  if (!poly) return;
  const values = (hist || []).map(valueFn).filter((v) => v != null);
  if (values.length < 2) {
    poly.setAttribute("points", "");
    return;
  }
  const points = values
    .map((v, i) => {
      const x = (i / (values.length - 1)) * 100;
      const y = 24 - (Math.max(0, Math.min(100, v)) / 100) * 24;
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(" ");
  poly.setAttribute("points", points);
}

// Wie renderSparklineFromHistory, aber ohne festen 0-100-Wertebereich -
// fuer Werte wie Traffic-Deltas, die keine natuerliche Obergrenze haben
// (anders als dBm/°C/Prozent). Skaliert relativ zum groessten Wert im
// sichtbaren Fenster (mindestens 1, um Division durch 0 zu vermeiden).
function renderAutoScaleSparkline(key, hist, valueFn) {
  const svg = document.getElementById(`res-${key}-spark`);
  const poly = svg && svg.querySelector("polyline");
  if (!poly) return;
  const values = (hist || []).map(valueFn).filter((v) => v != null);
  if (values.length < 2) {
    poly.setAttribute("points", "");
    return;
  }
  const max = Math.max(...values, 1);
  const points = values
    .map((v, i) => {
      const x = (i / (values.length - 1)) * 100;
      const y = 24 - (Math.max(0, v) / max) * 24;
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    })
    .join(" ");
  poly.setAttribute("points", points);
}

// service/router/wireguard_history: JSON-Array der letzten 60
// {"rx_delta_bytes":N,"tx_delta_bytes":N,"t":...}-Samples (Delta seit
// dem letzten Poll, NICHT die kumulativen Zaehlerstaende - siehe
// wg_traffic_history() in rut-agent.sh) - NICHT ueber MQTT, nur
// lokaler Cache. Textlabel zeigt das juengste Delta, die Sparkline
// den Verlauf relativ skaliert (renderAutoScaleSparkline).
function renderWireguardTrafficHistory(hist) {
  const entries = Array.isArray(hist) ? hist : [];
  const last = entries.length ? entries[entries.length - 1] : null;
  setText("wg-rx-rate", last && last.rx_delta_bytes != null ? `+${formatBytes(last.rx_delta_bytes)}` : null);
  setText("wg-tx-rate", last && last.tx_delta_bytes != null ? `+${formatBytes(last.tx_delta_bytes)}` : null);
  renderAutoScaleSparkline("wgrx", entries, (h) => h.rx_delta_bytes);
  renderAutoScaleSparkline("wgtx", entries, (h) => h.tx_delta_bytes);
}

function loadPct(h, key) {
  return h.cpu_cores && h[key] != null ? Math.min(Math.round((h[key] * 100) / h.cpu_cores), 100) : null;
}
function memPctOf(h) {
  return h.mem_total_bytes && h.mem_available_bytes != null
    ? Math.round(((h.mem_total_bytes - h.mem_available_bytes) * 100) / h.mem_total_bytes)
    : null;
}

// service/router/resources: {"load_1m","load_5m","load_15m",
// "mem_total_bytes","mem_free_bytes","mem_available_bytes",
// "mem_cached_bytes","storage_total_bytes","storage_used_bytes",
// "storage_percent"} - siehe resources_status.py. RAM-Belegung nutzt
// "available" (nicht "free") als Basis, wie bei 'free -h' ueblich -
// reklamierbarer Cache zaehlt dort nicht als "belegt".
function renderLoadBar(idPrefix, loadValue, cores) {
  const fill = document.getElementById(`res-${idPrefix}-fill`);
  const text = document.getElementById(`res-${idPrefix}-text`);
  if (loadValue == null) {
    text.textContent = "--";
    fill.style.width = "0%";
    fill.classList.remove("warn", "danger");
    return;
  }
  const pct = cores ? Math.round((loadValue * 100) / cores) : null;
  text.textContent = pct != null ? `${loadValue} (${pct}%)` : `${loadValue}`;
  const fillPct = Math.min(pct ?? 0, 100);
  fill.style.width = `${fillPct}%`;
  fill.classList.toggle("warn", pct >= 80 && pct < 100);
  fill.classList.toggle("danger", pct >= 100);
}

function renderResources(res, hist) {
  const memFill = document.getElementById("res-mem-fill");
  const storageFill = document.getElementById("res-storage-fill");
  if (!res) {
    renderLoadBar("load1", null);
    renderLoadBar("load5", null);
    renderLoadBar("load15", null);
    document.getElementById("res-mem-text").textContent = "--";
    document.getElementById("res-storage-text").textContent = "--";
    memFill.style.width = "0%";
    storageFill.style.width = "0%";
    ["load1", "load5", "load15", "mem", "storage"].forEach((k) => renderSparklineFromHistory(k, null, () => null));
    return;
  }

  renderLoadBar("load1", res.load_1m, res.cpu_cores);
  renderLoadBar("load5", res.load_5m, res.cpu_cores);
  renderLoadBar("load15", res.load_15m, res.cpu_cores);

  const memUsed = res.mem_total_bytes != null && res.mem_available_bytes != null
    ? res.mem_total_bytes - res.mem_available_bytes : null;
  const memPct = memUsed != null && res.mem_total_bytes ? Math.round((memUsed * 100) / res.mem_total_bytes) : null;
  document.getElementById("res-mem-text").textContent = memUsed != null
    ? `${formatBytes(memUsed)} / ${formatBytes(res.mem_total_bytes)} (${memPct}%)`
    : "--";
  memFill.style.width = `${memPct ?? 0}%`;
  memFill.classList.toggle("warn", memPct >= 80 && memPct < 95);
  memFill.classList.toggle("danger", memPct >= 95);

  const stPct = res.storage_percent;
  document.getElementById("res-storage-text").textContent = res.storage_used_bytes != null
    ? `${formatBytes(res.storage_used_bytes)} / ${formatBytes(res.storage_total_bytes)} (${stPct}%)`
    : "--";
  storageFill.style.width = `${stPct ?? 0}%`;
  storageFill.classList.toggle("warn", stPct >= 80 && stPct < 95);
  storageFill.classList.toggle("danger", stPct >= 95);

  renderSparklineFromHistory("load1", hist, (h) => loadPct(h, "load_1m"));
  renderSparklineFromHistory("load5", hist, (h) => loadPct(h, "load_5m"));
  renderSparklineFromHistory("load15", hist, (h) => loadPct(h, "load_15m"));
  renderSparklineFromHistory("mem", hist, memPctOf);
  renderSparklineFromHistory("storage", hist, (h) => h.storage_percent);
}

// service/router/data_quota: {"sim1":{...}|null,"sim2":{...}|null} -
// beide Bloecke nur zeigen, wenn fuer die jeweilige SIM tatsaechlich ein
// Limit in RutOS konfiguriert ist (siehe quota_json() im Daemon).
function renderQuota(quota) {
  const sim1 = quota && quota.sim1;
  const sim2 = quota && quota.sim2;
  renderQuotaSim(1, sim1);
  renderQuotaSim(2, sim2);
  document.getElementById("quota-none").classList.toggle("hidden", !!(sim1 || sim2));
}

function renderQuotaSim(n, q) {
  const block = document.getElementById(`quota-sim${n}`);
  if (!q) {
    block.classList.add("hidden");
    return;
  }
  block.classList.remove("hidden");
  const pct = Math.max(0, Math.min(100, q.percent_used ?? 0));
  document.getElementById(`quota-sim${n}-text`).textContent =
    `${formatBytes(q.used_bytes)} / ${formatBytes(q.total_bytes)} (${pct}%)`;
  const fill = document.getElementById(`quota-sim${n}-fill`);
  fill.style.width = `${pct}%`;
  fill.classList.toggle("warn", pct >= 80 && pct < 95);
  fill.classList.toggle("danger", pct >= 95);
  document.getElementById(`quota-sim${n}-reset`).textContent =
    q.reset_at ? `Läuft zurück am ${q.reset_at}` : "";
}

const MULTIWAN_TYPE_LABEL = { wireless: "WLAN", mobile: "Mobilfunk", ethernet: "Ethernet", unknown: "--" };
const MULTIWAN_STATUS_LABEL = {
  online: "Online", offline: "Offline", notracking: "kein Tracking", disabled: "Deaktiviert",
};

// service/router/multiwan: {"interfaces":[{name,type,status,up,enabled,
// uptime_s,traffic_percent,track_ip[]},...]} - siehe multiwan_status.py.
function renderMultiwan(multiwan) {
  const body = document.getElementById("multiwan-table-body");
  const interfaces = (multiwan && multiwan.interfaces) || [];
  if (!interfaces.length) {
    body.innerHTML = `<tr><td colspan="5">keine Daten</td></tr>`;
    return;
  }
  body.innerHTML = interfaces.map((iface) => {
    const statusLabel = MULTIWAN_STATUS_LABEL[iface.status] || iface.status || "--";
    const statusClass = iface.up ? "ok" : (iface.enabled ? "bad" : "muted");
    const traffic = iface.traffic_percent != null ? `${iface.traffic_percent}%` : "--";
    return `<tr>
      <td>${iface.name}</td>
      <td>${MULTIWAN_TYPE_LABEL[iface.type] || "--"}</td>
      <td class="status-${statusClass}">${statusLabel}</td>
      <td>${iface.uptime_s != null ? formatDuration(iface.uptime_s) : "--"}</td>
      <td>${traffic}</td>
    </tr>`;
  }).join("");
}

// Gebuendelte, chronologische Ereignis-Liste - fuehrt den neuen
// gemeinsamen Ringpuffer service/router/events_log (siehe log_event()
// in common.sh: signal/gps/resources/wireguard) mit den schon
// bestehenden, separaten History-Topics zusammen
// (multiwan_history/wifi_clients_history/reboot_history), damit man
// nicht mehr jede Karte einzeln nach Ereignissen absuchen muss. quota
// bewusst nicht dabei - quota_alert wird anders als die anderen
// *_alert-Topics bei JEDEM Poll published (siehe common.sh), waere
// hier also Rauschen statt eines echten Ereignisses. reboot_history
// hatte bisher ueberhaupt keine GUI-Anzeige - taucht jetzt hier zum
// ersten Mal sichtbar auf.
const EVENT_CATEGORY_LABEL = {
  signal: "Signal", gps: "GPS", resources: "Auslastung", wireguard: "WireGuard",
  multiwan: "Multi-WAN", wifi: "WLAN-Client", reboot: "Neustart",
};

function normalizeEvents(topics) {
  const out = [];

  const eventsLog = topics[topicKey("service/router/events_log")];
  if (Array.isArray(eventsLog)) {
    for (const e of eventsLog) out.push({ category: e.category, label: e.label, t: e.t });
  }

  const multiwan = topics[topicKey("service/router/multiwan_history")];
  if (Array.isArray(multiwan)) {
    for (const e of multiwan) {
      const fromLabel = e.from ? `${MULTIWAN_TYPE_LABEL[e.from_type] || e.from_type} (${e.from})` : "keine WAN-Quelle";
      const toLabel = e.to ? `${MULTIWAN_TYPE_LABEL[e.to_type] || e.to_type} (${e.to})` : "keine WAN-Quelle";
      out.push({ category: "multiwan", label: `Failover: ${fromLabel} → ${toLabel}`, t: e.t });
    }
  }

  const wifiClients = topics[topicKey("service/router/wifi_clients_history")];
  if (Array.isArray(wifiClients)) {
    for (const e of wifiClients) {
      const label = e.event === "joined" ? "Verbunden" : "Getrennt";
      const who = e.name ? `${e.name} (${e.mac})` : e.mac;
      out.push({ category: "wifi", label: `WLAN ${label}: ${who}`, t: e.t });
    }
  }

  const reboots = topics[topicKey("service/router/reboot_history")];
  if (Array.isArray(reboots)) {
    for (const e of reboots) {
      out.push({ category: "reboot", label: `Router-Neustart erkannt (Uptime beim Dienst-Start: ${e.uptime_s_at_detection}s)`, t: e.t });
    }
  }

  return out.sort((a, b) => (b.t || 0) - (a.t || 0));
}

function renderEventsTimeline(topics) {
  const el = document.getElementById("events-timeline");
  if (!el) return;
  const events = normalizeEvents(topics).slice(0, 50);
  if (!events.length) {
    el.innerHTML = `<p class="hint">Noch keine Ereignisse beobachtet.</p>`;
    return;
  }
  el.innerHTML = events.map((e) => {
    const time = e.t != null
      ? new Date(e.t * 1000).toLocaleString([], { day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" })
      : "--";
    const cat = EVENT_CATEGORY_LABEL[e.category] || e.category || "";
    return `<div class="peer">
      <div class="peer-row"><span><span class="hint">[${cat}]</span> ${e.label}</span><span>${time}</span></div>
    </div>`;
  }).join("");
}

// service/router/multiwan_history: JSON-Array der letzten (max. 20)
// Wechsel der aktiven WAN-Quelle [{from,from_type,to,to_type,t},...] -
// siehe rut-agent.sh's publish_multiwan(). Wie resources_history/
// signal_history NICHT ueber MQTT, nur lokaler Cache (tmpfs) - anders als
// dort aber ein Eintrag PRO WECHSEL (Event-Log), nicht pro Poll, daher
// hier als Liste statt Sparkline dargestellt. "vor X" nutzt bewusst die
// Browser-Uhrzeit (anders als bei WireGuard oben, das extra
// router_time mitschickt) - hier reicht eine grobe Angabe, keine so
// enge Kopplung an eine laufende Verbindung.
function renderMultiwanHistory(history) {
  const el = document.getElementById("multiwan-history");
  const entries = Array.isArray(history) ? history : [];
  if (!entries.length) {
    el.innerHTML = `<p class="hint">Noch kein Wechsel der aktiven WAN-Quelle beobachtet.</p>`;
    return;
  }
  const nowS = Date.now() / 1000;
  el.innerHTML = entries.slice().reverse().map((e) => {
    const fromLabel = e.from ? `${MULTIWAN_TYPE_LABEL[e.from_type] || e.from_type} (${e.from})` : "keine WAN-Quelle";
    const toLabel = e.to ? `${MULTIWAN_TYPE_LABEL[e.to_type] || e.to_type} (${e.to})` : "keine WAN-Quelle";
    const ago = e.t != null ? `vor ${formatDuration(Math.max(0, Math.round(nowS - e.t)))}` : "--";
    return `<div class="peer">
      <div class="peer-row"><span>${fromLabel} → ${toLabel}</span><span>${ago}</span></div>
    </div>`;
  }).join("");
}

// service/router/wifi_clients: {"count":N,"clients":[{mac,name,ssid,
// ifname,signal_dbm,connected_time_s},...],"static_hosts":[{mac,name,ip,
// connected},...]} - siehe wifi_clients.py. "name" kommt aus einer festen
// DHCP-Reservierung (uci dhcp.@host[]) oder ersatzweise aus
// /tmp/dhcp.leases - ohne Treffer bleibt es null und nur die MAC wird
// angezeigt. Tabelle statt Liste, da reine "wer ist gerade da"-Momentaufnahme
// (Gegenstueck: renderWifiStaticHosts() unten fuer bekannte Geraete inkl.
// Verbunden/Getrennt-Status).
function renderWifiClients(data) {
  const table = document.getElementById("wifi-clients-table");
  const tableWrap = table.closest(".table-scroll");
  const emptyHint = document.getElementById("wifi-clients-empty-hint");
  const tbody = document.getElementById("wifi-clients-table-body");
  const clients = (data && data.clients) || [];
  if (!clients.length) {
    tableWrap.classList.add("hidden");
    emptyHint.classList.remove("hidden");
    tbody.innerHTML = "";
    return;
  }
  tableWrap.classList.remove("hidden");
  emptyHint.classList.add("hidden");
  tbody.innerHTML = clients.map((c) => `
    <tr>
      <td>${c.name ? `${c.name} <span class="hint">(${c.mac})</span>` : c.mac}</td>
      <td>${c.ssid || "--"}</td>
      <td>${c.signal_dbm != null ? `${c.signal_dbm} dBm` : "--"}</td>
      <td>${c.connected_time_s != null ? formatDuration(c.connected_time_s) : "--"}</td>
    </tr>
  `).join("");
}

// service/router/wifi_clients_history: JSON-Array der letzten (max. 30)
// Verbindungs-/Trennungs-Events [{event,mac,ssid,ifname,t},...] - siehe
// wifi_clients.py's update_client_history(). Wie multiwan_history NICHT
// ueber MQTT, nur lokaler Cache, ein Eintrag PRO EVENT statt pro Poll.
// Bewusst OHNE gruen/rot-Punkt (anders als renderWifiStaticHosts() unten):
// hier sind es zwei getrennte Momentereignisse in einer chronologischen
// Liste, kein Dauerzustand - ein Punkt suggerierte faelschlich Status.
function renderWifiClientHistory(history) {
  const el = document.getElementById("wifi-clients-history");
  const entries = Array.isArray(history) ? history : [];
  if (!entries.length) {
    el.innerHTML = `<p class="hint">Noch keine Verbindungs-/Trennungs-Events beobachtet.</p>`;
    return;
  }
  el.innerHTML = entries.slice().reverse().map((e) => {
    const label = e.event === "joined" ? "Verbunden" : "Getrennt";
    const who = e.name ? `${e.name} (${e.mac})` : e.mac;
    const ssid = e.ssid ? ` (${e.ssid})` : "";
    const time = e.t != null ? new Date(e.t * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }) : "--";
    return `<div class="peer">
      <div class="peer-row"><span>${label}: ${who}${ssid}</span><span>${time}</span></div>
    </div>`;
  }).join("");
}

// static_hosts aus service/router/wifi_clients (siehe oben): ALLE festen
// DHCP-Reservierungen, nicht nur die gerade verbundenen - Dauerzustand
// pro Geraet, daher hier (anders als die Verlaufsliste oben) bewusst MIT
// gruen/rot-Punkt wie z.B. bei WireGuard-Peers.
function renderWifiStaticHosts(data) {
  const el = document.getElementById("wifi-static-hosts");
  const hosts = (data && data.static_hosts) || [];
  if (!hosts.length) {
    el.innerHTML = `<p class="hint">Keine festen DHCP-Reservierungen konfiguriert.</p>`;
    return;
  }
  el.innerHTML = hosts.map((h) => {
    const dot = h.connected ? "on" : "off";
    const status = h.connected ? "Verbunden" : "Getrennt";
    const ip = h.ip ? `, ${h.ip}` : "";
    return `<div class="peer">
      <div class="peer-row"><span><span class="dot ${dot}"></span>${h.name} <span class="hint">(${h.mac}${ip})</span></span><span>${status}</span></div>
    </div>`;
  }).join("");
}

// service/router/speedtest: {"state":...,"server":...,"download_mbps":...,
// "upload_mbps":...} - siehe run_speedtest_async()/speedtest_state_json()
// in common.sh. "state" kommt roh vom RutOS-eigenen Binary bzw. von uns
// selbst (idle/starting/timeout) - hier auf deutsche Labels gemappt.
const SPEEDTEST_STATE_LABEL = {
  idle: "Noch nicht gestartet",
  starting: "Wird gestartet…",
  FINDING_SERVER: "Suche Server…",
  TESTING_DOWNLOAD: "Teste Download…",
  TESTING_UPLOAD: "Teste Upload…",
  COOLDOWN: "Test läuft aus…",
  FINISHED: "Fertig",
  timeout: "Zeitüberschreitung (kein Ergebnis)",
};
const SPEEDTEST_RUNNING_STATES = new Set(["starting", "FINDING_SERVER", "TESTING_DOWNLOAD", "TESTING_UPLOAD", "COOLDOWN"]);

function renderSpeedtest(data) {
  const state = data && data.state;
  setText("speedtest-status", SPEEDTEST_STATE_LABEL[state] || (state ? state : null));
  setText("speedtest-down", data && data.download_mbps != null ? `${data.download_mbps} Mbit/s` : null);
  setText("speedtest-up", data && data.upload_mbps != null ? `${data.upload_mbps} Mbit/s` : null);
  setText("speedtest-server", data && data.server ? data.server : null);

  const btn = document.getElementById("btn-speedtest");
  const running = SPEEDTEST_RUNNING_STATES.has(state);
  if (!btn.dataset.pending) btn.disabled = running;
  if (running) btn.textContent = "Test läuft…";
  else btn.textContent = "Speedtest starten";
}

// ---------------------------------------------------------------------------
// Steuerung
// ---------------------------------------------------------------------------
function bindControls() {
  controlsBound = true;

  bindSwitch("sw-wifi", "wifi");
  bindSwitch("sw-wifi24", "wifi24");
  bindSwitch("sw-wifi5", "wifi5");
  bindSwitch("sw-mobiledata", "mobile-data");

  document.getElementById("sel-sim").addEventListener("change", async (e) => {
    e.target.disabled = true;
    await apiPost("control", { control: "sim", value: e.target.value });
    e.target.disabled = false;
    refreshStatus();
  });

  document.getElementById("btn-mobile-restart").addEventListener("click", async (e) => {
    const btn = e.currentTarget;
    if (!confirm("Mobilfunk-Verbindung neu starten? Die Datenverbindung ist kurz unterbrochen.")) return;
    btn.disabled = true;
    btn.textContent = "Wird neu gestartet…";
    try {
      await apiPost("control", { control: "mobile-restart", value: "1" });
    } finally {
      setTimeout(() => {
        btn.disabled = false;
        btn.textContent = "Mobilfunk-Verbindung neu starten";
      }, 3000);
    }
  });

  document.getElementById("btn-reboot").addEventListener("click", async () => {
    if (!confirm("Router jetzt neu starten? Alle Verbindungen (auch dieses GUI) werden kurz getrennt.")) return;
    await apiPost("control", { control: "reboot", value: "1" });
    alert("Neustart ausgelöst.");
  });

  document.getElementById("btn-speedtest").addEventListener("click", async (e) => {
    const btn = e.currentTarget;
    btn.dataset.pending = "1";
    btn.disabled = true;
    btn.textContent = "Wird gestartet…";
    try {
      await apiPost("control", { control: "speedtest", value: "1" });
    } finally {
      delete btn.dataset.pending;
    }
    refreshStatus();
  });
}

function bindSwitch(id, control) {
  const el = document.getElementById(id);
  el.addEventListener("change", async () => {
    el.dataset.pending = "1";
    el.disabled = true;
    const value = el.checked ? "1" : "0";
    try {
      await apiPost("control", { control, value });
    } finally {
      el.disabled = false;
      delete el.dataset.pending;
    }
  });
}

// ---------------------------------------------------------------------------
// Admin: Dienst neu starten, Konfiguration
// ---------------------------------------------------------------------------
document.getElementById("btn-restart").addEventListener("click", async () => {
  const btn = document.getElementById("btn-restart");
  btn.disabled = true;
  await apiPost("restart");
  setTimeout(() => { btn.disabled = false; refreshStatus(); }, 3000);
});

// Log-Auszug (action=logs, siehe rut-agent-api's do_logs()) - manuell per
// Button geladen (kein Auto-Polling wie beim Status), analog zum
// Speedtest. "keine Zeilen" heisst i.d.R. einfach: seit dem letzten
// Logread-Rotation-Zyklus nichts Neues, kein Fehlerzustand.
async function loadLogs() {
  const el = document.getElementById("agent-logs");
  el.textContent = "Lade...";
  const res = await apiGet("logs", { lines: 150 });
  if (res.error) {
    el.textContent = `Fehler: ${res.error}`;
    return;
  }
  const lines = res.lines || [];
  el.textContent = lines.length ? lines.join("\n") : "(keine Log-Zeilen gefunden)";
  el.scrollTop = el.scrollHeight;
}

document.getElementById("btn-logs-refresh").addEventListener("click", loadLogs);

// Config-Export (action=config_export, siehe rut-agent-api's
// do_config_export()) - per fetch()+Blob (POST, sid im Body wie bei
// apiPost) statt einer echten Browser-Navigation (window.open), die
// sid vorher im Query-String gebraucht haette (siehe
// sonst waere sie im Browser-Verlauf sichtbar. Content-Disposition liefert
// der Server zwar weiterhin mit,
// die greift aber nur bei einer echten Navigation - der Dateiname wird
// hier deshalb selbst gesetzt.
document.getElementById("btn-config-export").addEventListener("click", async () => {
  const usp = new URLSearchParams({ action: "config_export", sid: getSid() });
  const res = await fetch(API, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body: usp.toString(),
  });
  if (!res.ok) {
    const err = await res.json().catch(() => null);
    alert((err && err.error) || "Config-Export fehlgeschlagen.");
    return;
  }
  const blob = await res.blob();
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = "rut-agent.conf.txt";
  a.click();
  URL.revokeObjectURL(url);
});

async function loadConfig() {
  const cfg = await apiGet("config");
  if (cfg.error) return;
  document.getElementById("cfg-mqtt-enabled").checked = !!cfg.mqtt_enabled;
  document.getElementById("cfg-mqtt-host").value = cfg.mqtt_host ?? "";
  document.getElementById("cfg-mqtt-port").value = cfg.mqtt_port ?? "";
  document.getElementById("cfg-mqtt-user").value = cfg.mqtt_user ?? "";
  document.getElementById("cfg-mqtt-pass").placeholder = cfg.mqtt_pass_set ? "gesetzt - leer lassen zum Beibehalten" : "kein Passwort gesetzt";
  document.getElementById("cfg-mac-iface").value = cfg.mac_iface ?? "";
  document.getElementById("cfg-poll-system").value = cfg.poll_interval_system ?? "";
  document.getElementById("cfg-poll-datausage").value = cfg.poll_interval_datausage ?? "";
  document.getElementById("cfg-wg-enabled").checked = !!cfg.wg_enabled;
  document.getElementById("cfg-wg-interval").value = cfg.wg_interval ?? "";
  document.getElementById("cfg-handshake-timeout").value = cfg.handshake_timeout ?? "";
}

document.getElementById("config-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const fields = {
    mqtt_enabled: document.getElementById("cfg-mqtt-enabled").checked ? "1" : "0",
    mqtt_host: document.getElementById("cfg-mqtt-host").value,
    mqtt_port: document.getElementById("cfg-mqtt-port").value,
    mqtt_user: document.getElementById("cfg-mqtt-user").value,
    mac_iface: document.getElementById("cfg-mac-iface").value,
    poll_interval_system: document.getElementById("cfg-poll-system").value,
    poll_interval_datausage: document.getElementById("cfg-poll-datausage").value,
    wg_enabled: document.getElementById("cfg-wg-enabled").checked ? "1" : "0",
    wg_interval: document.getElementById("cfg-wg-interval").value,
    handshake_timeout: document.getElementById("cfg-handshake-timeout").value,
  };
  const pass = document.getElementById("cfg-mqtt-pass").value;
  if (pass) fields.mqtt_pass = pass;

  const res = await apiPost("save-config", fields);
  document.getElementById("config-note").textContent = res.error || res.note || (res.saved ? "Gespeichert." : "Fehler beim Speichern.");
  document.getElementById("cfg-mqtt-pass").value = "";
});

// ---------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------
// Beim Neuladen der Seite (nicht beim ersten Login): sessionStorage haelt
// die sid nur fuer diesen Browser-Tab, ueberlebt aber einen Reload -
// direkt mit ihr weiterarbeiten statt erneut nach Benutzer/Passwort zu
// fragen. Ist sie abgelaufen, faengt refreshStatus() den Fehler ab und
// zeigt den Login wieder.
(function init() {
  if (getSid()) {
    loginOverlay.classList.add("hidden");
    appRoot.classList.remove("hidden");
    startPolling();
  }
})();

// Link zur RutOS-WebUI (Port 80/443 desselben Hosts) mit Anmeldung: erst
// per POST das "token"-Cookie setzen lassen (siehe do_webui_sso in
// rut-agent-api - Cookies sind nicht portgebunden), dann oeffnen. Fenster
// synchron oeffnen (Popup-Blocker), Ziel erst nach dem fetch setzen.
// Schlaegt das SSO fehl, landet man trotzdem auf der normalen WebUI-
// Anmeldeseite - der Link bleibt also immer nutzbar.
document.getElementById("webui-link").addEventListener("click", async (e) => {
  e.preventDefault();
  const url = `${location.protocol}//${location.hostname}/`;
  const win = window.open("", "_blank");
  try { await apiPost("webui_sso"); } catch { /* egal, Login-Seite als Fallback */ }
  if (win) win.location.href = url;
  else location.href = url;
});
