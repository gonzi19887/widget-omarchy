import http from "node:http";
import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import os from "node:os";
import { execFile, spawn } from "node:child_process";
import { promisify } from "node:util";
import pino from "pino";
import makeWASocket, {
  useMultiFileAuthState,
  fetchLatestBaileysVersion,
  DisconnectReason,
  Browsers,
  downloadMediaMessage,
} from "@whiskeysockets/baileys";

const execFileAsync = promisify(execFile);

const HOST = "127.0.0.1";
const PORT = 47821;

const STATE_DIR = path.join(os.homedir(), ".local", "state", "gonzidesing-whatsapp");
const AUTH_DIR = path.join(STATE_DIR, "auth");
const MEDIA_DIR = path.join(STATE_DIR, "media");
const QR_PATH = path.join(STATE_DIR, "qr.png");
const STORE_PATH = path.join(STATE_DIR, "store.json");

const MAX_BODY_BYTES = 64 * 1024;
const MAX_CHATS_STORED = 100;
const MAX_CHATS_RETURNED = 40;
const MAX_MESSAGES_PER_CHAT = 50;
const MAX_MESSAGES_RETURNED = 40;
const MAX_PREVIEW_LEN = 140;
const MAX_TEXT_LEN = 4000;
const MAX_CAPTION_LEN = 2000;
const MAX_NAME_LEN = 80;
const MAX_MEDIA_FILES = 120;
const MAX_MEDIA_BYTES = 15 * 1024 * 1024;
const MAX_RAW_MEDIA_MESSAGES = 300;
const MAX_HISTORY_MEDIA_DOWNLOADS = 25;
const HISTORY_MEDIA_CONCURRENCY = 2;
const ALLOWED_IMAGE_EXTS = new Set([".png", ".jpg", ".jpeg", ".webp", ".gif"]);

const logger = pino({ level: "silent" });

let state = "connecting"; // "connecting" | "qr" | "connected" | "disconnected"
let qrUpdatedAt = null;
let phone = null;
let sock = null;
let socketSeq = 0;
let reconnectTimer = null;
let reconnectAttempts = 0;
let isStarting = false;

let store = {
  contacts: {},
  chats: {},
  messages: {},
};

// Track unread message keys in memory for best-effort read receipts.
const unreadKeys = new Map();

// Keep recent raw media messages in memory for background/lazy downloads.
const rawMediaMessages = new Map();
const inFlightMediaDownloads = new Set();

let activeAudioProc = null;
let playingAudioPath = null;

let saveTimer = null;

function truncate(str, maxLen) {
  if (typeof str !== "string") return "";
  const cleaned = str.trim();
  if (cleaned.length <= maxLen) return cleaned;
  return cleaned.slice(0, maxLen);
}

function isIgnoredJid(jid) {
  if (!jid || typeof jid !== "string") return true;
  return jid === "status@broadcast" || jid.endsWith("@newsletter");
}

function normalizeTimestamp(ts) {
  if (ts == null) return Date.now();
  if (typeof ts === "object" && typeof ts.toNumber === "function") {
    ts = ts.toNumber();
  } else if (typeof ts === "object" && typeof ts.low === "number") {
    ts = ts.low;
  }
  const num = Number(ts);
  if (!Number.isFinite(num) || num <= 0) return Date.now();
  // Convert Unix seconds to milliseconds if needed.
  return num < 1e12 ? num * 1000 : num;
}

function formatPhoneFromJid(jid) {
  if (!jid || typeof jid !== "string") return "";
  return jid.split("@")[0].split(":")[0];
}

function resolveName(jid, fallback) {
  if (store.contacts[jid]) return truncate(store.contacts[jid], MAX_NAME_LEN);
  if (store.chats[jid]?.name) return truncate(store.chats[jid].name, MAX_NAME_LEN);
  if (fallback) return truncate(fallback, MAX_NAME_LEN);
  return truncate(formatPhoneFromJid(jid) || jid, MAX_NAME_LEN);
}

function unwrapMessage(msg) {
  if (!msg || typeof msg !== "object") return null;
  if (msg.ephemeralMessage?.message) return unwrapMessage(msg.ephemeralMessage.message);
  if (msg.viewOnceMessage?.message) return unwrapMessage(msg.viewOnceMessage.message);
  if (msg.viewOnceMessageV2?.message) return unwrapMessage(msg.viewOnceMessageV2.message);
  if (msg.documentWithCaptionMessage?.message) {
    return unwrapMessage(msg.documentWithCaptionMessage.message);
  }
  return msg;
}

function extractMessageText(rawMessage) {
  const m = unwrapMessage(rawMessage);
  if (!m) return "";

  if (typeof m.conversation === "string" && m.conversation.trim()) {
    return truncate(m.conversation, MAX_TEXT_LEN);
  }
  if (typeof m.extendedTextMessage?.text === "string" && m.extendedTextMessage.text.trim()) {
    return truncate(m.extendedTextMessage.text, MAX_TEXT_LEN);
  }
  if (m.imageMessage) {
    const cap = m.imageMessage.caption?.trim();
    return truncate(cap ? cap : "[Image]", MAX_TEXT_LEN);
  }
  if (m.videoMessage) {
    const cap = m.videoMessage.caption?.trim();
    return truncate(cap ? cap : "[Video]", MAX_TEXT_LEN);
  }
  if (m.audioMessage) return "[Audio]";
  if (m.stickerMessage) return "[Sticker]";
  if (m.documentMessage) {
    const cap = m.documentMessage.caption?.trim();
    const fileName = m.documentMessage.fileName?.trim();
    if (cap) return truncate(cap, MAX_TEXT_LEN);
    if (fileName) return truncate(`[Document: ${fileName}]`, MAX_TEXT_LEN);
    return "[Document]";
  }
  if (m.contactMessage || m.contactsArrayMessage) return "[Contact]";
  if (m.locationMessage || m.liveLocationMessage) return "[Location]";
  if (m.pollCreationMessage || m.pollCreationMessageV3) return "[Poll]";
  return "";
}

async function ensureDirs() {
  await fsp.mkdir(STATE_DIR, { recursive: true, mode: 0o700 });
  await fsp.chmod(STATE_DIR, 0o700).catch(() => {});
  await fsp.mkdir(AUTH_DIR, { recursive: true, mode: 0o700 });
  await fsp.chmod(AUTH_DIR, 0o700).catch(() => {});
  await fsp.mkdir(MEDIA_DIR, { recursive: true, mode: 0o700 });
  await fsp.chmod(MEDIA_DIR, 0o700).catch(() => {});
}

function mimeFromExt(ext) {
  switch (ext.toLowerCase()) {
    case ".png":
      return "image/png";
    case ".webp":
      return "image/webp";
    case ".gif":
      return "image/gif";
    default:
      return "image/jpeg";
  }
}

function extFromImageMime(mime) {
  const base = String(mime || "").split(";")[0].trim().toLowerCase();
  if (base === "image/png") return ".png";
  if (base === "image/webp") return ".webp";
  return ".jpg";
}

function extFromAudioMime(mime) {
  const base = String(mime || "").split(";")[0].trim().toLowerCase();
  if (base === "audio/ogg") return ".ogg";
  if (base === "audio/mp4") return ".m4a";
  if (base === "audio/mpeg") return ".mp3";
  return ".ogg";
}

function extractAudioDuration(audioMessage) {
  const raw = audioMessage?.seconds;
  if (raw == null) return null;
  const num =
    typeof raw === "object" && typeof raw.toNumber === "function"
      ? raw.toNumber()
      : Number(raw);
  if (!Number.isFinite(num) || num <= 0) return null;
  const secs = Math.floor(num);
  if (secs <= 0) return null;
  return Math.min(secs, 3600);
}

function rememberRawMediaMessage(id, waMsg) {
  if (!id || !waMsg?.message) return;
  const unwrapped = unwrapMessage(waMsg.message);
  if (!unwrapped?.imageMessage && !unwrapped?.audioMessage) return;

  if (rawMediaMessages.has(id)) {
    rawMediaMessages.delete(id);
  }
  rawMediaMessages.set(id, waMsg);
  while (rawMediaMessages.size > MAX_RAW_MEDIA_MESSAGES) {
    const oldestKey = rawMediaMessages.keys().next().value;
    if (oldestKey === undefined) break;
    rawMediaMessages.delete(oldestKey);
  }
}

function stopActiveAudio() {
  const proc = activeAudioProc;
  activeAudioProc = null;
  playingAudioPath = null;
  if (proc) {
    try {
      proc.kill("SIGTERM");
    } catch {
      // Ignore kill errors if process already exited.
    }
  }
}

function sanitizeMediaId(id) {
  const cleaned = String(id || "")
    .replace(/[^a-zA-Z0-9_-]/g, "_")
    .slice(0, 80);
  return cleaned || `img-${Date.now()}`;
}

async function pruneMedia() {
  try {
    const names = await fsp.readdir(MEDIA_DIR);
    if (names.length <= MAX_MEDIA_FILES) return;

    const entries = [];
    for (const name of names) {
      const fullPath = path.join(MEDIA_DIR, name);
      try {
        const st = await fsp.stat(fullPath);
        if (st.isFile()) {
          entries.push({ fullPath, mtimeMs: st.mtimeMs });
        }
      } catch {
        // Ignore files removed concurrently.
      }
    }

    if (entries.length <= MAX_MEDIA_FILES) return;
    entries.sort((a, b) => b.mtimeMs - a.mtimeMs);
    for (const entry of entries.slice(MAX_MEDIA_FILES)) {
      await fsp.unlink(entry.fullPath).catch(() => {});
    }
  } catch {
    // Ignore transient media directory errors.
  }
}

async function resolveMediaFile(inputPath) {
  if (typeof inputPath !== "string" || !inputPath.trim()) {
    throw Object.assign(new Error("Invalid path"), { statusCode: 400 });
  }

  const resolvedMediaDir = path.resolve(MEDIA_DIR);
  const resolvedTarget = path.resolve(inputPath.trim());
  if (!resolvedTarget.startsWith(resolvedMediaDir + path.sep)) {
    throw Object.assign(new Error("Path outside media directory"), { statusCode: 403 });
  }

  let realMediaDir;
  let realTarget;
  try {
    realMediaDir = await fsp.realpath(resolvedMediaDir);
    realTarget = await fsp.realpath(resolvedTarget);
  } catch {
    throw Object.assign(new Error("File not found"), { statusCode: 404 });
  }

  if (!realTarget.startsWith(realMediaDir + path.sep)) {
    throw Object.assign(new Error("Path outside media directory"), { statusCode: 403 });
  }

  let st;
  try {
    st = await fsp.stat(realTarget);
  } catch {
    throw Object.assign(new Error("File not found"), { statusCode: 404 });
  }
  if (!st.isFile()) {
    throw Object.assign(new Error("Path is not a file"), { statusCode: 400 });
  }

  return realTarget;
}

async function ensureMediaDownloaded(jid, msgId, waMsg) {
  if (!jid || !msgId || !waMsg?.message || !sock) return;
  if (inFlightMediaDownloads.has(msgId)) return;

  const unwrapped = unwrapMessage(waMsg.message);
  const imageMessage = unwrapped?.imageMessage || null;
  const audioMessage = unwrapped?.audioMessage || null;
  if (!imageMessage && !audioMessage) return;

  const existingList = store.messages[jid];
  const existingEntry = Array.isArray(existingList)
    ? existingList.find((m) => m.id === msgId)
    : null;
  if (imageMessage && existingEntry?.imagePath && fs.existsSync(existingEntry.imagePath)) {
    return;
  }
  if (audioMessage && existingEntry?.audioPath && fs.existsSync(existingEntry.audioPath)) {
    return;
  }

  const mediaInfo = imageMessage || audioMessage;
  const rawLen = mediaInfo?.fileLength;
  const declaredSize =
    rawLen != null
      ? typeof rawLen === "object" && typeof rawLen.toNumber === "function"
        ? rawLen.toNumber()
        : Number(rawLen)
      : 0;
  if (Number.isFinite(declaredSize) && declaredSize > MAX_MEDIA_BYTES) {
    return;
  }

  const currentSock = sock;
  inFlightMediaDownloads.add(msgId);
  try {
    const buffer = await downloadMediaMessage(
      waMsg,
      "buffer",
      {},
      { logger, reuploadRequest: currentSock.updateMediaMessage }
    );
    if (!Buffer.isBuffer(buffer) || buffer.length === 0 || buffer.length > MAX_MEDIA_BYTES) {
      return;
    }

    await ensureDirs();
    const ext = imageMessage
      ? extFromImageMime(imageMessage.mimetype || "")
      : extFromAudioMime(audioMessage.mimetype || "");
    const outPath = path.join(MEDIA_DIR, `${sanitizeMediaId(msgId)}${ext}`);
    await fsp.writeFile(outPath, buffer, { mode: 0o600 });
    await fsp.chmod(outPath, 0o600).catch(() => {});

    const list = store.messages[jid];
    if (Array.isArray(list)) {
      const target = list.find((m) => m.id === msgId);
      if (target) {
        if (imageMessage) {
          target.imagePath = outPath;
        } else {
          target.audioPath = outPath;
          if (!target.audioDuration) {
            target.audioDuration = extractAudioDuration(audioMessage);
          }
        }
        scheduleSave();
      }
    }

    await pruneMedia();
  } catch {
    // Ignore transient download errors; message remains stored with null media path.
  } finally {
    inFlightMediaDownloads.delete(msgId);
  }
}

function queueHistoryMediaDownloads(items) {
  if (!Array.isArray(items) || items.length === 0) return;
  const sorted = [...items]
    .sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0))
    .slice(0, MAX_HISTORY_MEDIA_DOWNLOADS);

  let idx = 0;
  async function worker() {
    while (idx < sorted.length) {
      const item = sorted[idx++];
      if (!item) break;
      await ensureMediaDownloaded(item.jid, item.id, item.waMsg);
    }
  }

  const count = Math.min(HISTORY_MEDIA_CONCURRENCY, sorted.length);
  for (let i = 0; i < count; i++) {
    void worker();
  }
}

async function loadStore() {
  try {
    const raw = await fsp.readFile(STORE_PATH, "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed === "object") {
      store.contacts = parsed.contacts && typeof parsed.contacts === "object" ? parsed.contacts : {};
      store.chats = parsed.chats && typeof parsed.chats === "object" ? parsed.chats : {};
      store.messages = parsed.messages && typeof parsed.messages === "object" ? parsed.messages : {};
    }
  } catch {
    // Start with empty store if missing or unreadable.
  }
}

function pruneStore() {
  const chatEntries = Object.values(store.chats);
  if (chatEntries.length > MAX_CHATS_STORED) {
    chatEntries.sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0));
    const keep = new Set(chatEntries.slice(0, MAX_CHATS_STORED).map((c) => c.jid));
    for (const jid of Object.keys(store.chats)) {
      if (!keep.has(jid)) {
        delete store.chats[jid];
        delete store.messages[jid];
        unreadKeys.delete(jid);
      }
    }
  }

  for (const jid of Object.keys(store.messages)) {
    const list = store.messages[jid];
    if (!Array.isArray(list)) {
      delete store.messages[jid];
      continue;
    }
    if (list.length > MAX_MESSAGES_PER_CHAT) {
      store.messages[jid] = list.slice(-MAX_MESSAGES_PER_CHAT);
    }
  }
}

function scheduleSave() {
  if (saveTimer) return;
  saveTimer = setTimeout(async () => {
    saveTimer = null;
    try {
      pruneStore();
      const tmpPath = `${STORE_PATH}.tmp`;
      const payload = JSON.stringify(store);
      await fsp.writeFile(tmpPath, payload, { mode: 0o600 });
      await fsp.chmod(tmpPath, 0o600).catch(() => {});
      await fsp.rename(tmpPath, STORE_PATH);
    } catch {
      // Ignore transient disk errors.
    }
  }, 500);
}

function upsertContact(contact) {
  if (!contact?.id || isIgnoredJid(contact.id)) return;
  const name = truncate(contact.name || contact.notify || contact.verifiedName || "", MAX_NAME_LEN);
  if (!name) return;
  store.contacts[contact.id] = name;
  if (store.chats[contact.id]) {
    store.chats[contact.id].name = name;
  }
}

function upsertChat(chat) {
  const jid = chat?.id || chat?.jid;
  if (isIgnoredJid(jid)) return;

  const existing = store.chats[jid];
  const isGroup = jid.endsWith("@g.us");
  const name = truncate(
    chat.name || chat.subject || store.contacts[jid] || existing?.name || formatPhoneFromJid(jid),
    MAX_NAME_LEN
  );
  const ts =
    chat.conversationTimestamp != null
      ? normalizeTimestamp(chat.conversationTimestamp)
      : existing?.timestamp || 0;
  const unreadCount =
    typeof chat.unreadCount === "number" && chat.unreadCount >= 0
      ? chat.unreadCount
      : existing?.unreadCount || 0;

  store.chats[jid] = {
    jid,
    name,
    lastMessage: existing?.lastMessage || "",
    timestamp: ts,
    unreadCount,
    isGroup,
  };
}

function appendMessage(jid, entry, { updateUnread = false, rawKey = null } = {}) {
  if (isIgnoredJid(jid)) return false;
  if (!store.messages[jid]) store.messages[jid] = [];

  const list = store.messages[jid];
  if (entry.id && list.some((m) => m.id === entry.id)) {
    return false;
  }

  list.push(entry);
  list.sort((a, b) => a.timestamp - b.timestamp);
  if (list.length > MAX_MESSAGES_PER_CHAT) {
    store.messages[jid] = list.slice(-MAX_MESSAGES_PER_CHAT);
  }

  const existing = store.chats[jid];
  const isGroup = jid.endsWith("@g.us");
  const name = resolveName(jid, !entry.fromMe && !isGroup ? entry.sender : undefined);
  const prevUnread = existing?.unreadCount || 0;

  store.chats[jid] = {
    jid,
    name,
    lastMessage: truncate(entry.text, MAX_PREVIEW_LEN),
    timestamp: Math.max(existing?.timestamp || 0, entry.timestamp),
    unreadCount: updateUnread ? prevUnread + 1 : prevUnread,
    isGroup,
  };

  if (updateUnread && rawKey) {
    const keys = unreadKeys.get(jid) || [];
    keys.push(rawKey);
    if (keys.length > 50) keys.splice(0, keys.length - 50);
    unreadKeys.set(jid, keys);
  }

  return true;
}

function handleIncomingWAMessage(msg, isRealtimeNotify, { downloadMedia = false } = {}) {
  const jid = msg?.key?.remoteJid;
  if (isIgnoredJid(jid)) return null;
  if (!msg.message) return null;

  // Ignore protocol/reaction-only system frames with no displayable text.
  const unwrapped = unwrapMessage(msg.message);
  const imageMessage = unwrapped?.imageMessage || null;
  const audioMessage = unwrapped?.audioMessage || null;
  const text = extractMessageText(msg.message);
  if (!text) return null;

  const fromMe = Boolean(msg.key.fromMe);
  const participant = msg.key.participant || jid;
  const pushName = truncate(msg.pushName || "", MAX_NAME_LEN);
  if (!fromMe && pushName && !jid.endsWith("@g.us") && !store.contacts[jid]) {
    store.contacts[jid] = pushName;
  }

  const sender = fromMe ? "Me" : resolveName(participant, pushName);
  const timestamp = normalizeTimestamp(msg.messageTimestamp);
  const id = msg.key.id || `${timestamp}-${Math.random().toString(36).slice(2, 8)}`;
  const audioDuration = audioMessage ? extractAudioDuration(audioMessage) : null;

  const entry = {
    id,
    fromMe,
    sender,
    text,
    imagePath: null,
    audioPath: null,
    audioDuration,
    timestamp,
  };

  const shouldNotify = isRealtimeNotify && !fromMe;
  const added = appendMessage(jid, entry, {
    updateUnread: shouldNotify,
    rawKey: shouldNotify ? msg.key : null,
  });

  if (!added && audioDuration && Array.isArray(store.messages[jid])) {
    const existing = store.messages[jid].find((m) => m.id === id);
    if (existing && !existing.audioDuration) {
      existing.audioDuration = audioDuration;
    }
  }

  const hasMedia = Boolean(imageMessage || audioMessage);
  if (hasMedia) {
    rememberRawMediaMessage(id, msg);
  }

  if (downloadMedia && hasMedia) {
    void ensureMediaDownloaded(jid, id, msg);
  }

  if (shouldNotify) {
    const title = jid.endsWith("@g.us")
      ? `${resolveName(jid)} (${sender})`
      : resolveName(jid, sender);
    const preview = truncate(text, MAX_PREVIEW_LEN);
    execFile("omarchy-notification-send", [truncate(title, MAX_NAME_LEN), preview], () => {
      // Best-effort notification; ignore errors.
    });
  }

  return { jid, id, timestamp, hasMedia, waMsg: msg };
}

async function removeQrFile() {
  await fsp.unlink(QR_PATH).catch(() => {});
}

async function clearAuthDir() {
  await fsp.rm(AUTH_DIR, { recursive: true, force: true }).catch(() => {});
  await ensureDirs();
}

function clearReconnectTimer() {
  if (reconnectTimer) {
    clearTimeout(reconnectTimer);
    reconnectTimer = null;
  }
}

function scheduleReconnect(delayMs) {
  clearReconnectTimer();
  const wait =
    typeof delayMs === "number"
      ? delayMs
      : Math.min(30000, 1000 * Math.pow(2, Math.min(reconnectAttempts, 5)));
  reconnectAttempts += 1;
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    startSocket().catch(() => {
      scheduleReconnect();
    });
  }, wait);
}

async function startSocket() {
  if (isStarting) return;
  isStarting = true;
  clearReconnectTimer();

  const mySeq = ++socketSeq;
  try {
    await ensureDirs();
    state = "connecting";

    const { state: authState, saveCreds } = await useMultiFileAuthState(AUTH_DIR);
    let version;
    try {
      const latest = await fetchLatestBaileysVersion();
      version = latest?.version;
    } catch {
      version = undefined;
    }

    const socket = makeWASocket({
      auth: authState,
      ...(version ? { version } : {}),
      logger,
      browser: Browsers.ubuntu("Omarchy"),
      printQRInTerminal: false,
      syncFullHistory: false,
      markOnlineOnConnect: false,
    });

    sock = socket;

    socket.ev.on("creds.update", saveCreds);

    socket.ev.on("connection.update", async (update) => {
      if (mySeq !== socketSeq) return;
      const { connection, lastDisconnect, qr } = update;

      if (qr) {
        try {
          await ensureDirs();
          await execFileAsync("qrencode", ["-s", "8", "-m", "2", "-o", QR_PATH, qr]);
          await fsp.chmod(QR_PATH, 0o600).catch(() => {});
          state = "qr";
          qrUpdatedAt = Date.now();
        } catch {
          // Keep state as connecting if qrencode fails transiently.
        }
      }

      if (connection === "open") {
        reconnectAttempts = 0;
        state = "connected";
        qrUpdatedAt = null;
        phone = formatPhoneFromJid(socket.user?.id) || socket.user?.id || null;
        await removeQrFile();
      } else if (connection === "close") {
        const statusCode =
          lastDisconnect?.error?.output?.statusCode ?? lastDisconnect?.error?.statusCode;
        const isLoggedOut = statusCode === DisconnectReason.loggedOut;

        if (isLoggedOut) {
          state = "disconnected";
          phone = null;
          qrUpdatedAt = null;
          await removeQrFile();
          await clearAuthDir();
          reconnectAttempts = 0;
          scheduleReconnect(1000);
        } else {
          state = "disconnected";
          scheduleReconnect();
        }
      }
    });

    socket.ev.on("messaging-history.set", ({ chats, contacts, messages }) => {
      if (mySeq !== socketSeq) return;
      if (Array.isArray(contacts)) {
        for (const c of contacts) upsertContact(c);
      }
      if (Array.isArray(chats)) {
        for (const ch of chats) upsertChat(ch);
      }
      const mediaQueue = [];
      if (Array.isArray(messages)) {
        for (const m of messages) {
          const info = handleIncomingWAMessage(m, false);
          if (info?.hasMedia) {
            mediaQueue.push(info);
          }
        }
      }
      if (mediaQueue.length > 0) {
        queueHistoryMediaDownloads(mediaQueue);
      }
      scheduleSave();
    });

    socket.ev.on("contacts.upsert", (contacts) => {
      if (mySeq !== socketSeq) return;
      if (Array.isArray(contacts)) {
        for (const c of contacts) upsertContact(c);
        scheduleSave();
      }
    });

    socket.ev.on("contacts.update", (contacts) => {
      if (mySeq !== socketSeq) return;
      if (Array.isArray(contacts)) {
        for (const c of contacts) upsertContact(c);
        scheduleSave();
      }
    });

    socket.ev.on("chats.upsert", (chats) => {
      if (mySeq !== socketSeq) return;
      if (Array.isArray(chats)) {
        for (const ch of chats) upsertChat(ch);
        scheduleSave();
      }
    });

    socket.ev.on("chats.update", (chats) => {
      if (mySeq !== socketSeq) return;
      if (Array.isArray(chats)) {
        for (const ch of chats) upsertChat(ch);
        scheduleSave();
      }
    });

    socket.ev.on("messages.upsert", ({ messages, type }) => {
      if (mySeq !== socketSeq) return;
      if (!Array.isArray(messages)) return;
      const isNotify = type === "notify";
      for (const m of messages) {
        handleIncomingWAMessage(m, isNotify, { downloadMedia: true });
      }
      scheduleSave();
    });
  } catch {
    state = "disconnected";
    scheduleReconnect();
  } finally {
    isStarting = false;
  }
}

function sendJson(res, statusCode, payload) {
  const body = JSON.stringify(payload);
  res.writeHead(statusCode, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(body),
    "Cache-Control": "no-store",
  });
  res.end(body);
}

function readJsonBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on("data", (chunk) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(Object.assign(new Error("Payload too large"), { statusCode: 413 }));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on("end", () => {
      if (chunks.length === 0) return resolve({});
      try {
        const parsed = JSON.parse(Buffer.concat(chunks).toString("utf8"));
        resolve(parsed);
      } catch {
        reject(Object.assign(new Error("Invalid JSON body"), { statusCode: 400 }));
      }
    });
    req.on("error", (err) => reject(err));
  });
}

function getUnreadTotal() {
  let total = 0;
  for (const chat of Object.values(store.chats)) {
    if (typeof chat.unreadCount === "number" && chat.unreadCount > 0) {
      total += chat.unreadCount;
    }
  }
  return total;
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url || "/", `http://${HOST}:${PORT}`);
    const pathname = url.pathname;

    if (req.method === "GET" && pathname === "/status") {
      return sendJson(res, 200, {
        state,
        unreadTotal: getUnreadTotal(),
        qrPath: fs.existsSync(QR_PATH) ? QR_PATH : null,
        qrUpdatedAt,
        phone,
        playingAudioPath,
      });
    }

    if (req.method === "GET" && pathname === "/chats") {
      const chats = Object.values(store.chats)
        .filter((c) => !isIgnoredJid(c.jid))
        .sort((a, b) => (b.timestamp || 0) - (a.timestamp || 0))
        .slice(0, MAX_CHATS_RETURNED);
      return sendJson(res, 200, { chats });
    }

    if (req.method === "GET" && pathname === "/messages") {
      const jid = url.searchParams.get("jid") || "";
      if (!jid || !jid.includes("@")) {
        return sendJson(res, 400, { error: "Missing or invalid jid parameter" });
      }
      const list = Array.isArray(store.messages[jid]) ? store.messages[jid] : [];
      const sorted = [...list]
        .sort((a, b) => a.timestamp - b.timestamp)
        .slice(-MAX_MESSAGES_RETURNED)
        .map((m) => ({
          ...m,
          imagePath: m.imagePath || null,
          audioPath: m.audioPath || null,
          audioDuration: m.audioDuration || null,
        }));

      for (const m of sorted) {
        if (!m.imagePath && !m.audioPath && rawMediaMessages.has(m.id)) {
          void ensureMediaDownloaded(jid, m.id, rawMediaMessages.get(m.id));
        }
      }

      return sendJson(res, 200, { jid, messages: sorted });
    }

    if (req.method === "POST" && pathname === "/send") {
      const body = await readJsonBody(req);
      const jid = typeof body?.jid === "string" ? body.jid.trim() : "";
      const text = typeof body?.text === "string" ? body.text.trim() : "";

      if (!jid || !jid.includes("@") || isIgnoredJid(jid)) {
        return sendJson(res, 400, { error: "Invalid jid" });
      }
      if (!text || text.length > MAX_TEXT_LEN) {
        return sendJson(res, 400, { error: "Text must be a non-empty string up to 4000 chars" });
      }
      if (!sock || state !== "connected") {
        return sendJson(res, 503, { error: "WhatsApp is not connected" });
      }

      const sent = await sock.sendMessage(jid, { text });
      const message = {
        id: sent?.key?.id || `local-${Date.now()}`,
        fromMe: true,
        sender: "Me",
        text,
        imagePath: null,
        audioPath: null,
        audioDuration: null,
        timestamp: Date.now(),
      };
      appendMessage(jid, message, { updateUnread: false });
      scheduleSave();
      return sendJson(res, 200, { ok: true, message });
    }

    if (req.method === "POST" && pathname === "/send-image") {
      const body = await readJsonBody(req);
      const jid = typeof body?.jid === "string" ? body.jid.trim() : "";
      const rawPath = typeof body?.path === "string" ? body.path.trim() : "";
      const caption =
        typeof body?.caption === "string" ? truncate(body.caption, MAX_CAPTION_LEN) : "";

      if (!jid || !jid.includes("@") || isIgnoredJid(jid)) {
        return sendJson(res, 400, { error: "Invalid jid" });
      }
      if (!rawPath) {
        return sendJson(res, 400, { error: "Invalid path" });
      }

      const resolvedPath = path.resolve(rawPath);
      const ext = path.extname(resolvedPath).toLowerCase();
      if (!ALLOWED_IMAGE_EXTS.has(ext)) {
        return sendJson(res, 400, { error: "Unsupported image extension" });
      }

      let st;
      try {
        st = await fsp.stat(resolvedPath);
      } catch {
        return sendJson(res, 400, { error: "Image file not found" });
      }
      if (!st.isFile()) {
        return sendJson(res, 400, { error: "Path is not a regular file" });
      }
      if (st.size <= 0 || st.size > MAX_MEDIA_BYTES) {
        return sendJson(res, 400, { error: "Image file must be between 1 byte and 15 MB" });
      }

      if (!sock || state !== "connected") {
        return sendJson(res, 503, { error: "WhatsApp is not connected" });
      }

      const buffer = await fsp.readFile(resolvedPath);
      if (buffer.length <= 0 || buffer.length > MAX_MEDIA_BYTES) {
        return sendJson(res, 400, { error: "Image file exceeds 15 MB limit" });
      }

      const mimetype = mimeFromExt(ext);
      const sent = await sock.sendMessage(jid, {
        image: buffer,
        mimetype,
        caption: caption || undefined,
      });

      await ensureDirs();
      const savedPath = path.join(MEDIA_DIR, `sent-${Date.now()}${ext}`);
      await fsp.writeFile(savedPath, buffer, { mode: 0o600 });
      await fsp.chmod(savedPath, 0o600).catch(() => {});

      const message = {
        id: sent?.key?.id || `local-${Date.now()}`,
        fromMe: true,
        sender: "You",
        text: caption || "[Image]",
        imagePath: savedPath,
        audioPath: null,
        audioDuration: null,
        timestamp: Date.now(),
      };

      appendMessage(jid, message, { updateUnread: false });
      scheduleSave();
      await pruneMedia();
      return sendJson(res, 200, { ok: true, message });
    }

    if (req.method === "POST" && pathname === "/pick-image") {
      try {
        const { stdout } = await execFileAsync(
          "zenity",
          [
            "--file-selection",
            "--title=Select image",
            "--file-filter=Images | *.png *.jpg *.jpeg *.webp *.gif",
          ],
          { timeout: 120000 }
        );
        const selected = (stdout || "").trim();
        if (!selected) {
          return sendJson(res, 200, { ok: false, cancelled: true });
        }
        return sendJson(res, 200, { ok: true, path: selected });
      } catch {
        return sendJson(res, 200, { ok: false, cancelled: true });
      }
    }

    if (req.method === "POST" && pathname === "/clipboard-image") {
      let typesOut = "";
      try {
        const result = await execFileAsync("wl-paste", ["--list-types"], { timeout: 3000 });
        typesOut = result?.stdout || "";
      } catch {
        return sendJson(res, 200, { ok: false, error: "no_image" });
      }

      const types = new Set(
        typesOut
          .split(/\r?\n/)
          .map((line) => line.trim())
          .filter(Boolean)
      );

      const preferred = ["image/png", "image/jpeg", "image/webp"];
      const mime = preferred.find((m) => types.has(m));
      if (!mime) {
        return sendJson(res, 200, { ok: false, error: "no_image" });
      }

      let buf;
      try {
        const result = await execFileAsync("wl-paste", ["--no-newline", "--type", mime], {
          encoding: "buffer",
          maxBuffer: MAX_MEDIA_BYTES,
          timeout: 5000,
        });
        buf = result?.stdout;
      } catch {
        return sendJson(res, 200, { ok: false, error: "no_image" });
      }

      if (!Buffer.isBuffer(buf) || buf.length === 0) {
        return sendJson(res, 200, { ok: false, error: "no_image" });
      }

      await ensureDirs();
      const ext = extFromImageMime(mime);
      const outPath = path.join(MEDIA_DIR, `clip-${Date.now()}${ext}`);
      await fsp.writeFile(outPath, buf, { mode: 0o600 });
      await fsp.chmod(outPath, 0o600).catch(() => {});
      await pruneMedia();

      return sendJson(res, 200, { ok: true, path: outPath, size: buf.length });
    }

    if (req.method === "POST" && pathname === "/copy-image") {
      const body = await readJsonBody(req);
      const resolvedPath = await resolveMediaFile(body?.path);
      const ext = path.extname(resolvedPath).toLowerCase();
      const mime = mimeFromExt(ext);
      const buf = await fsp.readFile(resolvedPath);

      const child = spawn("wl-copy", ["--type", mime], {
        detached: true,
        stdio: ["pipe", "ignore", "ignore"],
      });
      child.on("error", () => {});
      child.stdin.on("error", () => {});
      child.stdin.end(buf);
      child.unref();

      return sendJson(res, 200, { ok: true });
    }

    if (req.method === "POST" && pathname === "/open-image") {
      const body = await readJsonBody(req);
      const resolvedPath = await resolveMediaFile(body?.path);

      const child = spawn("xdg-open", [resolvedPath], {
        detached: true,
        stdio: "ignore",
      });
      child.on("error", () => {});
      child.unref();

      return sendJson(res, 200, { ok: true });
    }

    if (req.method === "POST" && pathname === "/play-audio") {
      const body = await readJsonBody(req);
      const resolvedPath = await resolveMediaFile(body?.path);

      if (activeAudioProc && playingAudioPath === resolvedPath) {
        stopActiveAudio();
        return sendJson(res, 200, { ok: true, playing: false, path: null });
      }

      stopActiveAudio();
      const child = spawn("/usr/bin/mpv", ["--no-video", "--really-quiet", resolvedPath], {
        stdio: "ignore",
      });
      activeAudioProc = child;
      playingAudioPath = resolvedPath;

      const clearIfCurrent = () => {
        if (activeAudioProc === child) {
          activeAudioProc = null;
          playingAudioPath = null;
        }
      };
      child.on("exit", clearIfCurrent);
      child.on("error", clearIfCurrent);

      return sendJson(res, 200, { ok: true, playing: true, path: resolvedPath });
    }

    if (req.method === "POST" && pathname === "/stop-audio") {
      stopActiveAudio();
      return sendJson(res, 200, { ok: true, playing: false });
    }

    if (req.method === "POST" && pathname === "/read") {
      const body = await readJsonBody(req);
      const jid = typeof body?.jid === "string" ? body.jid.trim() : "";
      if (!jid || !jid.includes("@")) {
        return sendJson(res, 400, { error: "Invalid jid" });
      }

      if (store.chats[jid]) {
        store.chats[jid].unreadCount = 0;
        scheduleSave();
      }

      const keys = unreadKeys.get(jid);
      unreadKeys.delete(jid);
      if (keys && keys.length > 0 && sock && state === "connected") {
        await sock.readMessages(keys).catch(() => {});
      }

      return sendJson(res, 200, { ok: true });
    }

    if (req.method === "POST" && pathname === "/logout") {
      clearReconnectTimer();
      const currentSock = sock;
      socketSeq += 1;
      sock = null;
      state = "disconnected";
      phone = null;
      qrUpdatedAt = null;

      if (currentSock) {
        await currentSock.logout().catch(() => {});
        try {
          currentSock.end(undefined);
        } catch {
          // Ignore close errors.
        }
      }

      await removeQrFile();
      await clearAuthDir();
      store = { contacts: {}, chats: {}, messages: {} };
      unreadKeys.clear();
      rawMediaMessages.clear();
      stopActiveAudio();
      await fsp.unlink(STORE_PATH).catch(() => {});

      reconnectAttempts = 0;
      startSocket().catch(() => {
        scheduleReconnect(1000);
      });

      return sendJson(res, 200, { ok: true });
    }

    if (req.method === "POST" && pathname === "/reconnect") {
      if (state === "disconnected" && !isStarting) {
        reconnectAttempts = 0;
        clearReconnectTimer();
        startSocket().catch(() => {
          scheduleReconnect(1000);
        });
      }
      return sendJson(res, 200, { ok: true });
    }

    return sendJson(res, 404, { error: "Not found" });
  } catch (err) {
    const statusCode = err?.statusCode || 500;
    return sendJson(res, statusCode, { error: err?.message || "Internal server error" });
  }
});

async function main() {
  await ensureDirs();
  await loadStore();

  server.listen(PORT, HOST, () => {
    startSocket().catch(() => {
      scheduleReconnect(1000);
    });
  });
}

process.on("SIGTERM", () => {
  clearReconnectTimer();
  stopActiveAudio();
  server.close(() => process.exit(0));
});

process.on("SIGINT", () => {
  clearReconnectTimer();
  stopActiveAudio();
  server.close(() => process.exit(0));
});

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
