// @ts-nocheck
// =====================================================================
// BOOK-IN · funzione "bookin" (Supabase Edge Function)
// Chiamata ogni minuto dal cron del database. Fa sei cose:
//   1. avvisa lo staff (notifica push) di ogni nuova prenotazione online
//   2. manda l'email di conferma dopo la prenotazione (con il file calendario)
//   3. manda il promemoria il giorno prima, con «Confermo / Annullo»
//   4. manda, se attivato, l'email del giorno dopo per chiedere una recensione Google
//   5. avvisa il cliente quando è il ristorante ad annullare la prenotazione
//   6. avvisa chi gestisce Book-in quando si iscrive un locale nuovo
// Le email partono solo se il locale le ha attivate in Book-in → Impostazioni → Email.
//
// Segreti in Supabase → Edge Functions → Secrets:
//   RESEND_API_KEY   chiave di resend.com (senza, le email non partono: il resto funziona)
//   BOOKIN_FROM      mittente, es. "Book-in <prenotazioni@tuodominio.be>" (dominio verificato su Resend)
//   BOOKIN_URL       (facoltativo) indirizzo dell'app, default https://bookin.larouge.be/bookin/
//   CRON_SECRET, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT  (già presenti per Rush)
// "Verify JWT" va DISATTIVATO per questa funzione (la verifica la fa il codice con CRON_SECRET).
// =====================================================================

const env = (k) => (globalThis.Deno ? Deno.env.get(k) : process.env[k]) || "";
const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type, x-cron-secret",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, "Content-Type": "application/json" } });
const enc = new TextEncoder();

// ---------- base64url ----------
function b64u(buf) {
  const b = new Uint8Array(buf);
  let s = "";
  for (let i = 0; i < b.length; i++) s += String.fromCharCode(b[i]);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
function unb64u(s) {
  s = String(s).replace(/-/g, "+").replace(/_/g, "/");
  while (s.length % 4) s += "=";
  const bin = atob(s);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function concat(...parts) {
  const len = parts.reduce((a, p) => a + p.length, 0);
  const out = new Uint8Array(len);
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}

// ---------- crypto ----------
const subtle = crypto.subtle;
async function hmac(key, data) {
  const k = await subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await subtle.sign("HMAC", k, data));
}

let vapidKey = null;
async function vapidSigningKey() {
  if (vapidKey) return vapidKey;
  const pub = unb64u(env("VAPID_PUBLIC_KEY"));
  const d = env("VAPID_PRIVATE_KEY");
  if (pub.length !== 65 || !d) throw new Error("chiavi VAPID mancanti");
  vapidKey = await subtle.importKey("jwk",
    { kty: "EC", crv: "P-256", x: b64u(pub.slice(1, 33)), y: b64u(pub.slice(33, 65)), d, ext: true },
    { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  return vapidKey;
}
const jwtCache = new Map();
async function vapidHeader(endpoint) {
  const aud = new URL(endpoint).origin;
  const now = Math.floor(Date.now() / 1000);
  const c = jwtCache.get(aud);
  if (c && c.exp - now > 3600) return c.h;
  const exp = now + 12 * 3600;
  const head = b64u(enc.encode(JSON.stringify({ typ: "JWT", alg: "ES256" })));
  const body = b64u(enc.encode(JSON.stringify({ aud, exp, sub: env("VAPID_SUBJECT") || "mailto:admin@rush.app" })));
  const sig = await subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await vapidSigningKey(), enc.encode(head + "." + body));
  const h = "vapid t=" + head + "." + body + "." + b64u(sig) + ", k=" + env("VAPID_PUBLIC_KEY");
  jwtCache.set(aud, { exp, h });
  return h;
}

// Cifratura aes128gcm (RFC 8188 + RFC 8291)
async function encryptPayload(p256dh, authSecret, payload) {
  const uaPublic = unb64u(p256dh);
  const auth = unb64u(authSecret);
  const local = await subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
  const asPublic = new Uint8Array(await subtle.exportKey("raw", local.publicKey));
  const uaKey = await subtle.importKey("raw", uaPublic, { name: "ECDH", namedCurve: "P-256" }, false, []);
  const ecdh = new Uint8Array(await subtle.deriveBits({ name: "ECDH", public: uaKey }, local.privateKey, 256));
  const prkKey = await hmac(auth, ecdh);
  const ikm = await hmac(prkKey, concat(enc.encode("WebPush: info\0"), uaPublic, asPublic, new Uint8Array([1])));
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const prk = await hmac(salt, ikm);
  const cek = (await hmac(prk, concat(enc.encode("Content-Encoding: aes128gcm\0"), new Uint8Array([1])))).slice(0, 16);
  const nonce = (await hmac(prk, concat(enc.encode("Content-Encoding: nonce\0"), new Uint8Array([1])))).slice(0, 12);
  const key = await subtle.importKey("raw", cek, { name: "AES-GCM" }, false, ["encrypt"]);
  const plain = concat(enc.encode(payload), new Uint8Array([2]));
  const cipher = new Uint8Array(await subtle.encrypt({ name: "AES-GCM", iv: nonce }, key, plain));
  const header = new Uint8Array(21);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, 4096);
  header[20] = 65;
  return concat(header, asPublic, cipher);
}


async function sendPush(m) {
  const payload = JSON.stringify({ title: m.title, body: m.body, url: m.url, tag: m.tag, icon: "bookin/icon-192.png", badge: "bookin/badge-96.png" });
  const body = await encryptPayload(m.p256dh, m.auth, payload);
  const res = await fetch(m.endpoint, {
    method: "POST",
    headers: {
      "Authorization": await vapidHeader(m.endpoint),
      "Content-Encoding": "aes128gcm",
      "Content-Type": "application/octet-stream",
      "TTL": "3600",
      "Urgency": "high",
    },
    body,
  });
  return res.status;
}

// ---------- database (chiave di servizio) ----------
function serviceHeaders() {
  const k = env("RUSH_SERVICE_KEY") || env("SUPABASE_SERVICE_ROLE_KEY");
  const h = { apikey: k, "Content-Type": "application/json" };
  if (k.startsWith("eyJ")) h.Authorization = "Bearer " + k;
  return h;
}
async function rpc(fn, args) {
  const res = await fetch(env("SUPABASE_URL") + "/rest/v1/rpc/" + fn, { method: "POST", headers: serviceHeaders(), body: JSON.stringify(args || {}) });
  const text = await res.text();
  if (!res.ok) throw new Error("rpc " + fn + ": " + text);
  return text ? JSON.parse(text) : null;
}

// ---------- testi delle email ----------
const L = {
  fr: { loc: "fr-BE", hi: "Bonjour {n},", pers: "{n} pers.", manage: "Gérer ma réservation", footer: "Réservation gérée avec Book-in",
    confirm: { subj: "Réservation confirmée · {v}", title: "Votre table est réservée", text: "Nous avons bien reçu votre réservation.", note: "Un empêchement ? Annulez en un clic pour libérer la table." },
    reminder: { subj: "Rappel : demain chez {v}", title: "À demain !", text: "Nous vous attendons demain. Pouvez-vous confirmer votre venue ?", yes: "Je confirme ma venue", no: "Annuler la réservation" },
    review: { subj: "Merci pour votre visite · {v}", title: "Merci d'être venu !", text: "Votre avis nous aide beaucoup. Il ne faut qu'une minute.", btn: "Laisser un avis sur Google" },
    cancel: { subj: "Réservation annulée · {v}", title: "Votre réservation a été annulée", text: "Nous sommes désolés : le restaurant a dû annuler votre réservation. Pour toute question, contactez-nous.", btn: "Réserver une autre date" } },
  nl: { loc: "nl-BE", hi: "Hallo {n},", pers: "{n} pers.", manage: "Mijn reservering beheren", footer: "Reservering beheerd met Book-in",
    confirm: { subj: "Reservering bevestigd · {v}", title: "Uw tafel is gereserveerd", text: "We hebben uw reservering goed ontvangen.", note: "Verhinderd? Annuleer in één klik zodat de tafel vrijkomt." },
    reminder: { subj: "Herinnering: morgen bij {v}", title: "Tot morgen!", text: "We verwachten u morgen. Kunt u uw komst bevestigen?", yes: "Ik bevestig mijn komst", no: "Reservering annuleren" },
    review: { subj: "Bedankt voor uw bezoek · {v}", title: "Bedankt voor uw bezoek!", text: "Uw mening helpt ons enorm. Het duurt maar een minuutje.", btn: "Laat een review achter op Google" },
    cancel: { subj: "Reservering geannuleerd · {v}", title: "Uw reservering is geannuleerd", text: "Het spijt ons: het restaurant heeft uw reservering moeten annuleren. Vragen? Neem gerust contact met ons op.", btn: "Een andere datum reserveren" } },
  en: { loc: "en-GB", hi: "Hi {n},", pers: "{n} guests", manage: "Manage my booking", footer: "Booking managed with Book-in",
    confirm: { subj: "Booking confirmed · {v}", title: "Your table is booked", text: "We've received your booking.", note: "Can't make it? Cancel in one click so we can free the table." },
    reminder: { subj: "Reminder: tomorrow at {v}", title: "See you tomorrow!", text: "We're looking forward to seeing you tomorrow. Can you confirm you're coming?", yes: "I'm coming", no: "Cancel booking" },
    review: { subj: "Thanks for your visit · {v}", title: "Thanks for coming!", text: "Your review really helps us. It only takes a minute.", btn: "Leave a Google review" },
    cancel: { subj: "Booking cancelled · {v}", title: "Your booking has been cancelled", text: "We're sorry: the restaurant had to cancel your booking. If you have any questions, please get in touch.", btn: "Book another date" } },
  it: { loc: "it-IT", hi: "Ciao {n},", pers: "{n} pers.", manage: "Gestisci la prenotazione", footer: "Prenotazione gestita con Book-in",
    confirm: { subj: "Prenotazione confermata · {v}", title: "Il tuo tavolo è prenotato", text: "Abbiamo ricevuto la tua prenotazione.", note: "Hai un imprevisto? Annulla con un clic per liberare il tavolo." },
    reminder: { subj: "Promemoria: domani da {v}", title: "A domani!", text: "Ti aspettiamo domani. Puoi confermare la tua presenza?", yes: "Confermo la presenza", no: "Annulla la prenotazione" },
    review: { subj: "Grazie della visita · {v}", title: "Grazie di essere venuti!", text: "La tua opinione ci aiuta molto. Basta un minuto.", btn: "Lascia una recensione su Google" },
    cancel: { subj: "Prenotazione annullata · {v}", title: "La tua prenotazione è stata annullata", text: "Ci dispiace: il ristorante ha dovuto annullare la tua prenotazione. Per qualsiasi domanda, contattaci.", btn: "Prenota un'altra data" } },
};
// testi extra della conferma: indicazioni, calendario, amici, richieste, bentornato, meteo
const X = {
  fr: { dirs: "Itinéraire", gcal: "Google Agenda", share: "Prévenir mes amis", shareMsg: "J'ai réservé chez {v} : {w} · {p}", noted: "Nous avons noté", back: "Quel plaisir de vous revoir ! Ce sera votre {n}e visite.", meteo: "Météo prévue",
    occ: { "Compleanno": "Anniversaire", "Anniversario": "Anniversaire de couple", "Appuntamento": "En amoureux", "Cena di lavoro": "Repas d'affaires", "Festa": "Fête", "Laurea": "Remise de diplôme", "Proposta di matrimonio": "Demande en mariage" } },
  nl: { dirs: "Route", gcal: "Google Agenda", share: "Vrienden laten weten", shareMsg: "Ik heb gereserveerd bij {v}: {w} · {p}", noted: "Genoteerd", back: "Fijn u terug te zien! Dit wordt uw {n}e bezoek.", meteo: "Verwacht weer",
    occ: { "Compleanno": "Verjaardag", "Anniversario": "Jubileum", "Appuntamento": "Romantisch etentje", "Cena di lavoro": "Zakelijk", "Festa": "Feest", "Laurea": "Afstuderen", "Proposta di matrimonio": "Huwelijksaanzoek" } },
  en: { dirs: "Directions", gcal: "Google Calendar", share: "Tell your friends", shareMsg: "I booked a table at {v}: {w} · {p}", noted: "We've noted", back: "Great to see you again! This will be your {n} visit.", meteo: "Forecast",
    occ: { "Compleanno": "Birthday", "Anniversario": "Anniversary", "Appuntamento": "Date night", "Cena di lavoro": "Business meal", "Festa": "Celebration", "Laurea": "Graduation", "Proposta di matrimonio": "Marriage proposal" } },
  it: { dirs: "Indicazioni", gcal: "Google Calendar", share: "Avvisa gli amici", shareMsg: "Ho prenotato da {v}: {w} · {p}", noted: "Abbiamo preso nota", back: "Che piacere rivederti! Sarà la tua {n}ª visita.", meteo: "Meteo previsto",
    occ: {} },
};
const OCC_EMOJI = { "Compleanno": "🎂", "Anniversario": "🥂", "Appuntamento": "🌹", "Cena di lavoro": "💼", "Festa": "🎉", "Laurea": "🎓", "Proposta di matrimonio": "🤫" };
const ordinalEn = (n) => n + ((n % 100 >= 11 && n % 100 <= 13) ? "th" : ({ 1: "st", 2: "nd", 3: "rd" }[n % 10] || "th"));
// meteo (open-meteo.com, gratuito, senza chiave): solo se mancano 7 giorni o meno
const wxIcon = (c) => c === 0 ? "☀️" : c <= 2 ? "🌤️" : c === 3 ? "☁️" : c <= 48 ? "🌫️" : c <= 57 ? "🌦️" : c <= 67 ? "🌧️" : c <= 77 ? "❄️" : c <= 82 ? "🌦️" : c <= 86 ? "🌨️" : "⛈️";
const wxCache = new Map();
async function weatherFor(r) {
  try {
    const day = String(r.day).slice(0, 10);
    const ahead = (new Date(day + "T12:00:00Z").getTime() - Date.now()) / 86400000;
    if (ahead > 7 || ahead < -1) return null;
    const lat = parseFloat(r.lat) || 50.8467, lng = parseFloat(r.lng) || 4.3525;
    const key = lat + "," + lng + "," + day, hit = wxCache.get(key);
    let p = hit && Date.now() - hit.t < 3600000 ? hit.p : null;
    if (!p) {
      const ctl = new AbortController(), tm = setTimeout(() => ctl.abort(), 3000);
      p = fetch("https://api.open-meteo.com/v1/forecast?latitude=" + lat + "&longitude=" + lng + "&hourly=temperature_2m,weather_code&timezone=Europe%2FBrussels&start_date=" + day + "&end_date=" + day, { signal: ctl.signal })
        .then((x) => (x.ok ? x.json() : null)).catch(() => null).finally(() => clearTimeout(tm));
      wxCache.set(key, { t: Date.now(), p });
    }
    const j = await p, h = Math.min(23, Math.floor((r.start || 0) / 60));
    const temp = j && j.hourly && j.hourly.temperature_2m ? j.hourly.temperature_2m[h] : null;
    const code = j && j.hourly && j.hourly.weather_code ? j.hourly.weather_code[h] : null;
    if (temp == null || code == null) return null;
    return wxIcon(code) + " " + Math.round(temp) + "°";
  } catch (e) { return null; }
}
const esc = (s) => String(s == null ? "" : s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const fill = (s, o) => String(s).replace(/\{(\w)\}/g, (_, k) => (o[k] == null ? "" : o[k]));
const hhmm = (m) => String(Math.floor(m / 60) % 24).padStart(2, "0") + ":" + String(m % 60).padStart(2, "0");
function fmtDay(day, loc) {
  const [y, mo, d] = String(day).slice(0, 10).split("-").map(Number);
  const s = new Intl.DateTimeFormat(loc, { weekday: "long", day: "numeric", month: "long", timeZone: "UTC" }).format(new Date(Date.UTC(y, mo - 1, d, 12)));
  return s.charAt(0).toUpperCase() + s.slice(1);
}
function inkFor(hex) {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex || ""); if (!m) return "#ffffff";
  const n = parseInt(m[1], 16), ch = [n >> 16 & 255, n >> 8 & 255, n & 255].map((v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); });
  return 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2] > 0.45 ? "#14161b" : "#ffffff";
}
function b64utf8(s) { const b = enc.encode(s); let o = ""; for (let i = 0; i < b.length; i++) o += String.fromCharCode(b[i]); return btoa(o); }
function icsFile(r, manage) {
  const p = (n) => String(n).padStart(2, "0");
  const [y, mo, d] = String(r.day).slice(0, 10).split("-").map(Number);
  const at = (m) => { const x = new Date(Date.UTC(y, mo - 1, d, 0, m)); return x.getUTCFullYear() + p(x.getUTCMonth() + 1) + p(x.getUTCDate()) + "T" + p(x.getUTCHours()) + p(x.getUTCMinutes()) + "00"; };
  const now = new Date(), stamp = now.getUTCFullYear() + p(now.getUTCMonth() + 1) + p(now.getUTCDate()) + "T" + p(now.getUTCHours()) + p(now.getUTCMinutes()) + "00Z";
  const e = (v) => String(v || "").replace(/[\;,]/g, (m) => "\\" + m).replace(/\n/g, "\\n");
  return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Book-in//EN", "CALSCALE:GREGORIAN", "METHOD:PUBLISH", "BEGIN:VEVENT",
    "UID:" + r.token + "@book-in", "DTSTAMP:" + stamp,
    "DTSTART;TZID=Europe/Brussels:" + at(r.start), "DTEND;TZID=Europe/Brussels:" + at(r.start + (r.duration || 90)),
    "SUMMARY:" + e(r.venue + " · " + r.party + " pers."), r.address ? "LOCATION:" + e(r.address) : "", "DESCRIPTION:" + e(manage),
    "END:VEVENT", "END:VCALENDAR"].filter(Boolean).join("\r\n");
}
function buildEmail(r, wx) {
  const t = L[r.lang] || L.fr, x = X[r.lang] || X.fr, k = t[r.kind], accent = /^#[0-9a-f]{6}$/i.test(r.accent || "") ? r.accent : "#3b5bdb", ink = inkFor(accent);
  const base = (env("BOOKIN_URL") || "https://bookin.larouge.be/bookin/").replace(/\/?$/, "/");
  const manage = base + "prenota.html#v=" + encodeURIComponent(r.slug) + "&r=" + r.token;
  const when = fmtDay(r.day, t.loc) + " · " + hhmm(r.start), pers = fill(t.pers, { n: r.party });
  const isBooking = r.kind === "confirm" || r.kind === "reminder";
  const occ = (r.tags || []).filter((o) => OCC_EMOJI[o]);
  const emoji = isBooking ? occ.map((o) => OCC_EMOJI[o]).join(" ") : "";
  const maps = r.address ? "https://www.google.com/maps/search/?api=1&query=" + encodeURIComponent(r.venue + ", " + r.address) : "";
  const p2 = (n) => String(n).padStart(2, "0");
  const [y, mo, d] = String(r.day).slice(0, 10).split("-").map(Number);
  const at = (m) => { const z = new Date(Date.UTC(y, mo - 1, d, 0, m)); return z.getUTCFullYear() + p2(z.getUTCMonth() + 1) + p2(z.getUTCDate()) + "T" + p2(z.getUTCHours()) + p2(z.getUTCMinutes()) + "00"; };
  const gcal = "https://calendar.google.com/calendar/render?action=TEMPLATE&text=" + encodeURIComponent(r.venue + " · " + pers) +
    "&dates=" + at(r.start) + "/" + at(r.start + (r.duration || 90)) + "&ctz=Europe/Brussels" +
    (r.address ? "&location=" + encodeURIComponent(r.address) : "") + "&details=" + encodeURIComponent(manage);
  const share = "https://wa.me/?text=" + encodeURIComponent(fill(x.shareMsg, { v: r.venue, w: when, p: pers }) + (maps ? "\n📍 " + maps : ""));
  const btn = (href, label, primary) => '<a href="' + esc(href) + '" style="display:block;text-align:center;padding:15px 18px;border-radius:14px;font-weight:700;font-size:16px;text-decoration:none;margin-top:10px;' +
    (primary ? "background:" + accent + ";color:" + ink : "background:#f1f3f5;color:#14161b") + '">' + esc(label) + "</a>";
  const pill = (href, label) => '<a href="' + esc(href) + '" style="display:inline-block;padding:10px 14px;margin:10px 6px 0 0;border-radius:999px;background:#f1f3f5;color:#14161b;font-weight:600;font-size:14px;text-decoration:none">' + esc(label) + "</a>";
  let buttons = "", textLinks = [];
  if (r.kind === "confirm") {
    buttons = btn(manage, t.manage, true) + '<div style="text-align:center">' + (maps ? pill(maps, "📍 " + x.dirs) : "") + pill(gcal, "🗓 " + x.gcal) + pill(share, "💬 " + x.share) + "</div>";
    textLinks = [t.manage + ": " + manage, ...(maps ? [x.dirs + ": " + maps] : []), x.gcal + ": " + gcal, x.share + ": " + share];
  }
  if (r.kind === "reminder") {
    buttons = btn(manage + "&a=confirm", k.yes, true) + btn(manage, k.no, false) + (maps ? '<div style="text-align:center">' + pill(maps, "📍 " + x.dirs) + "</div>" : "");
    textLinks = [k.yes + ": " + manage + "&a=confirm", k.no + ": " + manage, ...(maps ? [x.dirs + ": " + maps] : [])];
  }
  if (r.kind === "review") { buttons = btn(r.review_url, k.btn, true); textLinks = [k.btn + ": " + r.review_url]; }
  if (r.kind === "cancel") { const again = base + "prenota.html#" + encodeURIComponent(r.slug); buttons = btn(again, k.btn, true); textLinks = [k.btn + ": " + again]; }
  const showDetails = r.kind !== "review";
  // righe extra: bentornato, richieste del cliente, meteo, nota del locale
  const visits = +r.visits || 0;
  const back = r.kind === "confirm" && visits >= 1 ? fill(x.back, { n: r.lang === "en" ? ordinalEn(visits + 1) : visits + 1 }) : "";
  const asked = [...occ.map((o) => x.occ[o] || o), ...(String(r.note || "").trim() ? [String(r.note).trim()] : [])];
  const info = isBooking ? [
    ...(r.kind === "confirm" && asked.length ? [[x.noted, asked.join(" · ")]] : []),
    ...(wx ? [[x.meteo, wx]] : []),
    ...(String(r.policy || "").trim() ? [["", String(r.policy).trim()]] : []),
  ] : [];
  const colon = r.lang === "fr" ? " :" : ":"; // in francese lo spazio prima dei due punti
  const infoHtml = info.map(([l, v]) => '<p style="font-size:15px;line-height:1.45;margin:12px 0 0">' + (l ? '<span style="color:#5c636b">' + esc(l) + colon + "</span> " : "") + esc(v) + "</p>").join("");
  const html = '<!doctype html><html><body style="margin:0;background:#eceef1;font-family:-apple-system,Segoe UI,Roboto,Arial,sans-serif;color:#14161b">' +
    '<div style="max-width:520px;margin:0 auto;padding:24px 14px">' +
    '<div style="font-size:15px;font-weight:700;color:#5c636b;padding:0 6px 12px">' + esc(r.venue) + "</div>" +
    '<div style="background:#ffffff;border-radius:22px;padding:26px 24px">' +
    '<div style="font-size:15px;color:#5c636b">' + esc(fill(t.hi, { n: r.first_name || "" }).replace(" ,", ",")) + "</div>" +
    '<h1 style="font-size:24px;line-height:1.2;margin:6px 0 10px">' + esc(k.title) + (emoji ? " " + emoji : "") + "</h1>" +
    '<p style="font-size:16px;line-height:1.5;margin:0 0 16px">' + esc(k.text) + (back ? " " + esc(back) : "") + "</p>" +
    (showDetails ? '<div style="background:#f1f3f5;border-radius:16px;padding:14px 16px;font-size:16px;line-height:1.5"><b>' + esc(when) + "</b><br>" + esc(pers) + (r.address ? "<br>" + esc(r.address) : "") + "</div>" : "") +
    infoHtml +
    buttons +
    (r.kind === "confirm" ? '<p style="font-size:14px;color:#5c636b;margin:16px 0 0">' + esc(k.note) + "</p>" : "") +
    "</div>" +
    '<div style="font-size:12.5px;color:#868e96;text-align:center;padding:16px 6px;line-height:1.5">' + esc(r.venue) + (r.address ? " · " + esc(r.address) : "") + (r.phone ? " · " + esc(r.phone) : "") + "<br>" + esc(t.footer) + "</div>" +
    "</div></body></html>";
  const text = [fill(t.hi, { n: r.first_name || "" }), "", k.title + (emoji ? " " + emoji : ""), k.text + (back ? " " + back : ""), "", showDetails ? when + " · " + pers : "", showDetails && r.address ? r.address : "",
    ...info.map(([l, v]) => (l ? l + colon + " " : "") + v), "", ...textLinks, "", r.venue + (r.phone ? " · " + r.phone : "")].filter((z, i, a) => z !== "" || a[i - 1] !== "").join("\n");
  const mail = { subject: fill(k.subj, { v: r.venue }), html, text };
  if (r.kind === "confirm") mail.attachments = [{ filename: "prenotazione.ics", content: b64utf8(icsFile(r, manage)) }];
  return mail;
}

function fromFor(venue) {
  const f = env("BOOKIN_FROM") || "Book-in <onboarding@resend.dev>";
  const m = /<([^>]+)>/.exec(f), addr = m ? m[1] : f.trim();
  const name = String(venue || "Book-in").replace(/["<>\r\n]/g, "").slice(0, 60);
  return '"' + name + '" <' + addr + ">";
}
async function sendEmail(r) {
  const m = buildEmail(r, r.kind === "confirm" || r.kind === "reminder" ? await weatherFor(r) : null);
  const body = { from: fromFor(r.venue), to: [r.email], subject: m.subject, html: m.html, text: m.text };
  if (/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(r.reply_to || "")) body.reply_to = r.reply_to;
  if (m.attachments) body.attachments = m.attachments;
  const res = await fetch("https://api.resend.com/emails", {
    method: "POST",
    headers: { Authorization: "Bearer " + env("RESEND_API_KEY"), "Content-Type": "application/json", "Idempotency-Key": r.kind + "-" + r.id },
    body: JSON.stringify(body),
  });
  if (!res.ok) throw new Error("resend " + res.status + " " + (await res.text()).slice(0, 200));
  return true;
}

// ---------- lavori ----------
// avviso a chi gestisce Book-in: un locale nuovo si è iscritto
async function runNewVenues() {
  const rows = (await rpc("bk_job_new_venues", {})) || [];
  const base = (env("BOOKIN_URL") || "https://bookin.larouge.be/bookin/").replace(/\/?$/, "/");
  let sent = 0;
  for (const v of rows) {
    const when = new Intl.DateTimeFormat("it-IT", { dateStyle: "full", timeStyle: "short", timeZone: "Europe/Brussels" }).format(new Date(v.created_at));
    const page = base + "prenota.html#" + encodeURIComponent(v.slug), admin = base + "#admin";
    const html = '<div style="font-family:-apple-system,Segoe UI,Roboto,Arial,sans-serif;color:#14161b;max-width:520px;margin:0 auto;padding:24px 14px">' +
      '<h1 style="font-size:22px;margin:0 0 12px">Nuovo locale su Book-in</h1>' +
      '<p style="font-size:16px;line-height:1.5;margin:0 0 6px"><b>' + esc(v.name) + "</b></p>" +
      '<p style="font-size:15px;line-height:1.6;margin:0 0 16px;color:#5c636b">Titolare: ' + esc(v.owner || "—") + "<br>Creato: " + esc(when) + "<br>Pagina: " + esc(page) + "</p>" +
      '<a href="' + esc(admin) + '" style="display:inline-block;padding:13px 20px;border-radius:12px;background:#14161b;color:#fff;font-weight:700;text-decoration:none">Vedi tutti i locali</a></div>';
    const text = "Nuovo locale su Book-in\n\n" + v.name + "\nTitolare: " + (v.owner || "—") + "\nCreato: " + when + "\nPagina: " + page + "\n\nTutti i locali: " + admin;
    try {
      const res = await fetch("https://api.resend.com/emails", {
        method: "POST",
        headers: { Authorization: "Bearer " + env("RESEND_API_KEY"), "Content-Type": "application/json", "Idempotency-Key": "venue-" + v.id },
        body: JSON.stringify({ from: env("BOOKIN_FROM") || "Book-in <onboarding@resend.dev>", to: [v.to], subject: "Nuovo locale su Book-in: " + v.name, html, text }),
      });
      if (!res.ok) throw new Error("resend " + res.status);
      sent++;
    } catch (e) { console.error("email nuovo locale", v.id, String(e)); }
  }
  return { sent };
}
async function runPush() {
  const msgs = (await rpc("bk_job_push", {})) || [];
  if (!msgs.length) return { sent: 0 };
  if (!env("VAPID_PRIVATE_KEY")) return { sent: 0, skipped: "VAPID mancante" };
  const gone = []; let sent = 0, failed = 0;
  const res = await Promise.allSettled(msgs.map((m) => sendPush(m)));
  res.forEach((r, i) => {
    if (r.status === "fulfilled" && r.value >= 200 && r.value < 300) sent++;
    else { failed++; if (r.status === "fulfilled" && (r.value === 404 || r.value === 410)) gone.push(msgs[i].endpoint); }
  });
  if (gone.length) await rpc("bk_job_push_gone", { p_endpoints: gone });
  return { sent, failed, gone: gone.length };
}
async function runEmails(kind) {
  const rows = (await rpc("bk_job_email_claim", { p_kind: kind, p_limit: 40 })) || [];
  let sent = 0; const failed = [];
  for (const r of rows) {
    try { await sendEmail(r); sent++; } catch (e) { console.error("email", kind, r.id, String(e)); failed.push(r.id); }
  }
  if (failed.length) await rpc("bk_job_email_unclaim", { p_kind: kind, p_ids: failed });
  return { sent, failed: failed.length };
}

async function handle(req) {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "metodo non permesso" }, 405);
  const secret = env("CRON_SECRET");
  if (!secret || req.headers.get("x-cron-secret") !== secret) return json({ error: "non autorizzato" }, 401);
  const out = {};
  try { out.push = await runPush(); } catch (e) { out.push = { error: String(e).slice(0, 200) }; }
  if (env("RESEND_API_KEY")) {
    for (const kind of ["confirm", "reminder", "review", "cancel"]) {
      try { out[kind] = await runEmails(kind); } catch (e) { out[kind] = { error: String(e).slice(0, 200) }; }
    }
    try { out.venues = await runNewVenues(); } catch (e) { out.venues = { error: String(e).slice(0, 200) }; }
  } else out.email = "RESEND_API_KEY non impostata: email spente";
  return json(out);
}

if (globalThis.Deno) Deno.serve(handle);
// @ts-ignore: solo per i test locali con Node
if (typeof module !== "undefined") module.exports = { handle, buildEmail };
