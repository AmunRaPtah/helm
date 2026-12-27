// Session list + harness catalogue, shared by the sidebar, chat and palette.
import { api, emit, settings } from "./core.js";

export const store = { sessions: [], harnesses: null, usage: {}, connected: null, connErr: "" };

let hxP = null;
// /harnesses probes every CLI (~6s), so fetch it once in the background.
export function loadHarnesses(force = false) {
  if (force || !hxP) {
    hxP = api("GET", "/harnesses", null, 60)
      .then((r) => { store.harnesses = r; emit("harnesses", r); return r; })
      .catch((e) => { hxP = null; throw e; });
  }
  return hxP;
}
export const harnessOf = (id) => (store.harnesses || []).find((x) => x.id === id) || null;

/** Models of a harness as [{id, name, note}]. */
export const modelsOf = (hx) => (hx && (hx.model_info && hx.model_info.length ? hx.model_info : (hx.models || []).map((id) => ({ id, name: id })))) || [];
/** The model a chat is on, by name. */
export function modelName(s) {
  const hx = harnessOf(s.harness);
  const id = s.active_model || s.model || (hx && hx.default_model);
  const known = modelsOf(hx).find((m) => m.id === id);
  return s.model_label || (known && known.name) || (!s.model && hx && hx.default_model_name) || id || "Default model";
}

let usageAt = 0;
/** Plan allowance per harness; at most one request every 20 s. */
export async function refreshUsage() {
  if (Date.now() - usageAt < 20000) return;
  usageAt = Date.now();
  try { store.usage = (await api("GET", "/usage", null, 60)) || {}; emit("usage"); }
  catch { usageAt = 0; }
}
export function noteUsage(harness, usage) { store.usage = { ...store.usage, [harness]: usage }; emit("usage"); }

export function setConn(ok, err) {
  const changed = store.connected !== ok;
  store.connected = ok;
  store.connErr = ok ? "" : String(err || "");
  if (changed || !ok) emit("conn", { ok, err: store.connErr });
}

export async function refreshSessions() {
  try {
    store.sessions = await api("GET", "/sessions");
    setConn(true);
    emit("sessions", store.sessions);
  } catch (e) {
    setConn(false, e);
  }
  return store.sessions;
}

// "done" = finished a turn since you last looked: idle with events past the
// last seq seen in this app.
export function markSeen(s) {
  if (!s) return;
  const seen = { ...(settings.get("seen") || {}) };
  if ((seen[s.id] || 0) >= (s.last_seq || 0)) return;
  seen[s.id] = s.last_seq || 0;
  settings.set("seen", seen);
}
export function sessionStatus(s, openId = null) {
  if (s.state === "running") return "running";
  if (s.state === "starting") return "starting";
  if (s.state === "exited") return "exited";
  const seen = (settings.get("seen") || {})[s.id];
  if (s.id !== openId && seen != null && (s.last_seq || 0) > seen) return "done";
  return "idle";
}
export const STATUS_LABEL = { running: "Running", starting: "Starting", done: "Done, unread", idle: "Idle", exited: "Exited" };
