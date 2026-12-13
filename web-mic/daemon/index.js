import crypto from "node:crypto";
import { execFile as execFileCb, spawn } from "node:child_process";
import fs from "node:fs";
import fsp from "node:fs/promises";
import http from "node:http";
import https from "node:https";
import os from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { WebSocket, WebSocketServer } from "ws";

const execFile = promisify(execFileCb);

const CONTROL_HOST = "127.0.0.1";
const CONTROL_PORT = 47823;
const MEDIA_HOST = "0.0.0.0";
const MEDIA_PORT = 47822;
const MAX_CHUNK_BYTES = 64 * 1024;
const MAX_STDIN_BACKLOG_BYTES = 64 * 1024;
const VIRTUAL_SINK_NAME = "web_mic";
const VIRTUAL_SINK_DESC = "Phone_Web_Mic";
const PW_NODE_NAME = "gonzidesing-web-mic-stream";

const HOME_DIR = os.homedir();
const STATE_DIR = path.join(HOME_DIR, ".local", "state", "gonzidesing-web-mic");
const CERT_DIR = path.join(STATE_DIR, "cert");
const KEY_PATH = path.join(CERT_DIR, "key.pem");
const CERT_PATH = path.join(CERT_DIR, "cert.pem");
const CERT_IP_PATH = path.join(CERT_DIR, "ip.txt");
const QR_PATH = path.join(STATE_DIR, "qr.png");

const state = {
  active: false,
  streaming: false,
  muted: false,
  token: null,
  lanIp: null,
  url: null,
  qrUpdatedAt: null,
  clientIp: null,
  moduleId: null,
  previousDefaultSource: null,
  httpsServer: null,
  wss: null,
  activeWs: null,
  pwCat: null,
  pwCatLinked: false,
  pwLinkTimer: null,
};

let opQueue = Promise.resolve();

function enqueue(fn) {
  const next = opQueue.then(fn, fn);
  opQueue = next.catch(() => {});
  return next;
}

function log(...args) {
  console.log(new Date().toISOString(), "[web-mic]", ...args);
}

function logError(...args) {
  console.error(new Date().toISOString(), "[web-mic]", ...args);
}

async function ensureDirs() {
  await fsp.mkdir(STATE_DIR, { recursive: true, mode: 0o700 });
  await fsp.chmod(STATE_DIR, 0o700);
  await fsp.mkdir(CERT_DIR, { recursive: true, mode: 0o700 });
  await fsp.chmod(CERT_DIR, 0o700);
}

function isPrivateIpv4(ip) {
  if (ip.startsWith("10.") || ip.startsWith("192.168.")) return true;
  if (ip.startsWith("172.")) {
    const second = Number(ip.split(".")[1]);
    return second >= 16 && second <= 31;
  }
  return false;
}

async function detectLanIp() {
  const interfaces = os.networkInterfaces();

  // Prefer the interface serving the default IPv4 route.
  try {
    const { stdout } = await execFile("ip", ["-4", "route", "show", "default"]);
    const match = stdout.match(/\bdev\s+(\S+)/);
    if (match) {
      const ifaceName = match[1];
      const addrs = interfaces[ifaceName] || [];
      const found = addrs.find(
        (a) => a.family === "IPv4" && !a.internal && a.address
      );
      if (found) return found.address;
    }
  } catch {
    // Fall back to interface scan below.
  }

  let fallbackPublic = null;
  for (const addrs of Object.values(interfaces)) {
    if (!addrs) continue;
    for (const addr of addrs) {
      if (addr.family !== "IPv4" || addr.internal || !addr.address) continue;
      if (isPrivateIpv4(addr.address)) return addr.address;
      if (!fallbackPublic) fallbackPublic = addr.address;
    }
  }

  return fallbackPublic || "127.0.0.1";
}

async function ensureTlsCert(lanIp) {
  await ensureDirs();

  let needsCert = false;
  if (!fs.existsSync(KEY_PATH) || !fs.existsSync(CERT_PATH)) {
    needsCert = true;
  } else {
    try {
      const storedIp = (await fsp.readFile(CERT_IP_PATH, "utf8")).trim();
      if (storedIp !== lanIp) needsCert = true;
    } catch {
      needsCert = true;
    }
  }

  if (needsCert) {
    log(`Generating self-signed TLS certificate for IP ${lanIp}`);
    await execFile("openssl", [
      "req",
      "-x509",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-keyout",
      KEY_PATH,
      "-out",
      CERT_PATH,
      "-days",
      "365",
      "-subj",
      "/CN=Omarchy Web Mic",
      "-addext",
      `subjectAltName=IP:${lanIp}`,
    ]);
    await fsp.chmod(KEY_PATH, 0o600);
    await fsp.chmod(CERT_PATH, 0o644);
    await fsp.writeFile(CERT_IP_PATH, `${lanIp}\n`, { mode: 0o600 });
  }

  const [key, cert] = await Promise.all([
    fsp.readFile(KEY_PATH),
    fsp.readFile(CERT_PATH),
  ]);
  return { key, cert };
}

async function generateQr(url) {
  await ensureDirs();
  await execFile("qrencode", ["-s", "8", "-m", "2", "-o", QR_PATH, url]);
  await fsp.chmod(QR_PATH, 0o600);
  state.qrUpdatedAt = Date.now();
}

function constantTimeTokenMatch(provided, expected) {
  if (typeof provided !== "string" || typeof expected !== "string") {
    return false;
  }
  const a = Buffer.from(provided, "utf8");
  const b = Buffer.from(expected, "utf8");
  if (a.length !== b.length || a.length === 0) return false;
  return crypto.timingSafeEqual(a, b);
}

function extractToken(reqUrl) {
  try {
    const parsed = new URL(reqUrl, "https://localhost");
    return {
      pathname: parsed.pathname,
      token: parsed.searchParams.get("token") || "",
    };
  } catch {
    return { pathname: "", token: "" };
  }
}

function normalizeClientIp(remoteAddress) {
  if (!remoteAddress) return null;
  if (remoteAddress.startsWith("::ffff:")) {
    return remoteAddress.slice(7);
  }
  return remoteAddress;
}

async function cleanupStaleVirtualMic() {
  try {
    const { stdout } = await execFile("pactl", ["list", "short", "modules"]);
    for (const line of stdout.split("\n")) {
      if (line.includes(`sink_name=${VIRTUAL_SINK_NAME}`)) {
        const modId = line.trim().split(/\s+/)[0];
        if (modId) {
          log(`Unloading stale ${VIRTUAL_SINK_NAME} module ${modId}`);
          await execFile("pactl", ["unload-module", modId]).catch(() => {});
        }
      }
    }
  } catch {
    // Ignore if pactl list fails.
  }
}

async function startVirtualMic() {
  try {
    const { stdout } = await execFile("pactl", ["get-default-source"]);
    const current = stdout.trim();
    if (current && current !== VIRTUAL_SINK_NAME) {
      state.previousDefaultSource = current;
    }
  } catch (err) {
    logError("Failed to read current default source:", err.message);
  }

  await cleanupStaleVirtualMic();

  const { stdout: modOut } = await execFile("pactl", [
    "load-module",
    "module-null-sink",
    "media.class=Audio/Source/Virtual",
    `sink_name=${VIRTUAL_SINK_NAME}`,
    "channel_map=mono",
    `sink_properties=device.description=${VIRTUAL_SINK_DESC}`,
  ]);
  state.moduleId = modOut.trim();
  log(`Loaded virtual mic ${VIRTUAL_SINK_NAME} (module ${state.moduleId})`);

  await execFile("pactl", ["set-default-source", VIRTUAL_SINK_NAME]);
  startPwCat();
}

function stopPwCat() {
  if (state.pwLinkTimer) {
    clearTimeout(state.pwLinkTimer);
    state.pwLinkTimer = null;
  }
  state.pwCatLinked = false;
  const proc = state.pwCat;
  state.pwCat = null;
  if (!proc) return;

  try {
    if (proc.stdin && !proc.stdin.destroyed) {
      proc.stdin.end();
    }
  } catch {
    // Ignore stream close errors.
  }

  if (proc.exitCode === null && !proc.killed) {
    proc.kill("SIGTERM");
    setTimeout(() => {
      if (proc.exitCode === null && !proc.killed) {
        proc.kill("SIGKILL");
      }
    }, 1000).unref();
  }
}

function schedulePwLink(proc, attempt = 0) {
  if (state.pwCat !== proc || !state.active) return;
  if (attempt > 30) {
    logError("Timed out linking pw-cat to web_mic:input_MONO");
    return;
  }

  execFile("pw-link", [
    `${PW_NODE_NAME}:output_MONO`,
    `${VIRTUAL_SINK_NAME}:input_MONO`,
  ])
    .then(() => {
      if (state.pwCat === proc) {
        state.pwCatLinked = true;
        log(`Linked ${PW_NODE_NAME}:output_MONO -> ${VIRTUAL_SINK_NAME}:input_MONO`);
      }
    })
    .catch((err) => {
      const msg = (err.stderr || err.message || "").toLowerCase();
      if (msg.includes("file exists")) {
        state.pwCatLinked = true;
        return;
      }
      state.pwLinkTimer = setTimeout(() => schedulePwLink(proc, attempt + 1), 100);
    });
}

function startPwCat() {
  stopPwCat();

  // --target=0 and node.autoconnect=false guarantee pw-cat never connects to speakers.
  const proc = spawn(
    "pw-cat",
    [
      "--playback",
      "--raw",
      "--rate=48000",
      "--channels=1",
      "--channel-map=MONO",
      "--format=s16",
      "--latency=20ms",
      "--target=0",
      "-P",
      `{ node.name="${PW_NODE_NAME}" node.autoconnect=false }`,
      "-",
    ],
    {
      stdio: ["pipe", "ignore", "pipe"],
    }
  );

  state.pwCat = proc;
  state.pwCatLinked = false;

  proc.stdin.on("error", (err) => {
    if (err.code !== "EPIPE" && err.code !== "ERR_STREAM_DESTROYED") {
      logError("pw-cat stdin error:", err.message);
    }
  });

  proc.stderr.on("data", (chunk) => {
    const text = chunk.toString("utf8").trim();
    if (text) logError("pw-cat:", text);
  });

  proc.on("exit", (code, signal) => {
    if (state.pwCat === proc) {
      state.pwCat = null;
      state.pwCatLinked = false;
      log(`pw-cat exited (code=${code}, signal=${signal})`);
    }
  });

  schedulePwLink(proc, 0);
}

async function stopVirtualMic() {
  stopPwCat();

  if (state.moduleId) {
    const modId = state.moduleId;
    state.moduleId = null;
    await execFile("pactl", ["unload-module", modId]).catch((err) => {
      logError(`Failed to unload module ${modId}:`, err.message);
    });
  } else {
    await cleanupStaleVirtualMic();
  }

  if (state.previousDefaultSource) {
    const prev = state.previousDefaultSource;
    state.previousDefaultSource = null;
    await execFile("pactl", ["set-default-source", prev]).catch((err) => {
      logError(`Failed to restore default source ${prev}:`, err.message);
    });
  }
}

function getMobileHtml() {
  return `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no" />
  <title>Omarchy Web Mic</title>
  <style>
    :root {
      color-scheme: dark;
      --bg: #0f1117;
      --surface: #181c25;
      --border: #2a3142;
      --text: #eef2ff;
      --muted: #94a3b8;
      --accent: #3b82f6;
      --accent-hover: #2563eb;
      --danger: #ef4444;
      --danger-hover: #dc2626;
      --ok: #22c55e;
      --warn: #f59e0b;
    }
    * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
    html, body {
      margin: 0;
      padding: 0;
      height: 100%;
      background: var(--bg);
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    body {
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 20px;
    }
    .card {
      width: 100%;
      max-width: 400px;
      background: var(--surface);
      border: 1px solid var(--border);
      border-radius: 20px;
      padding: 28px 24px;
      box-shadow: 0 18px 48px rgba(0, 0, 0, 0.45);
      display: flex;
      flex-direction: column;
      gap: 22px;
    }
    .header {
      text-align: center;
    }
    h1 {
      margin: 0 0 8px 0;
      font-size: 1.5rem;
      font-weight: 700;
      letter-spacing: -0.02em;
    }
    .status-pill {
      display: inline-flex;
      align-items: center;
      gap: 8px;
      padding: 6px 14px;
      border-radius: 999px;
      background: rgba(148, 163, 184, 0.12);
      font-size: 0.9rem;
      color: var(--muted);
    }
    .dot {
      width: 10px;
      height: 10px;
      border-radius: 50%;
      background: var(--muted);
      transition: background 0.2s ease, box-shadow 0.2s ease;
    }
    .dot.live {
      background: var(--ok);
      box-shadow: 0 0 10px rgba(34, 197, 94, 0.8);
    }
    .dot.connecting {
      background: var(--warn);
      box-shadow: 0 0 10px rgba(245, 158, 11, 0.7);
    }
    .dot.error {
      background: var(--danger);
    }
    .meter-wrap {
      display: flex;
      flex-direction: column;
      gap: 8px;
    }
    .meter-label {
      display: flex;
      justify-content: space-between;
      font-size: 0.8rem;
      color: var(--muted);
    }
    .meter-track {
      width: 100%;
      height: 14px;
      border-radius: 999px;
      background: #0b0d12;
      border: 1px solid var(--border);
      overflow: hidden;
    }
    .meter-fill {
      height: 100%;
      width: 0%;
      border-radius: 999px;
      background: linear-gradient(90deg, #22c55e 0%, #eab308 75%, #ef4444 100%);
      transition: width 55ms linear;
    }
    .btn {
      width: 100%;
      min-height: 68px;
      border: none;
      border-radius: 16px;
      font-size: 1.15rem;
      font-weight: 700;
      color: #ffffff;
      background: var(--accent);
      cursor: pointer;
      transition: transform 0.1s ease, background 0.15s ease;
      touch-action: manipulation;
    }
    .btn:active { transform: scale(0.98); }
    .btn:hover { background: var(--accent-hover); }
    .btn.stop { background: var(--danger); }
    .btn.stop:hover { background: var(--danger-hover); }
    .hint {
      margin: 0;
      text-align: center;
      font-size: 0.82rem;
      line-height: 1.45;
      color: var(--muted);
    }
    .err-box {
      display: none;
      padding: 10px 12px;
      border-radius: 10px;
      background: rgba(239, 68, 68, 0.14);
      border: 1px solid rgba(239, 68, 68, 0.4);
      color: #fecaca;
      font-size: 0.85rem;
      line-height: 1.4;
      word-break: break-word;
    }
    .err-box.visible { display: block; }
    .btn-secondary {
      width: 100%;
      margin-top: 10px;
      padding: 12px 16px;
      border-radius: 12px;
      border: 1px solid var(--border);
      background: rgba(255, 255, 255, 0.04);
      color: var(--muted);
      font-size: 0.9rem;
      font-weight: 600;
      cursor: pointer;
    }
    .btn-secondary:disabled { opacity: 0.4; cursor: default; }
    .dim-overlay {
      display: none;
      position: fixed;
      inset: 0;
      z-index: 9999;
      background: #000000;
      color: #2b2b2b;
      align-items: center;
      justify-content: center;
      flex-direction: column;
      gap: 8px;
      text-align: center;
      font-size: 0.85rem;
      user-select: none;
      -webkit-user-select: none;
    }
    .dim-overlay.visible { display: flex; }
  </style>
</head>
<body>
  <div id="dimOverlay" class="dim-overlay" role="button" tabindex="0">
    <div>Mic active</div>
    <div>Tap anywhere to wake screen</div>
  </div>
  <main class="card">
    <div class="header">
      <h1>Omarchy Web Mic</h1>
      <div class="status-pill">
        <span id="dot" class="dot"></span>
        <span id="statusText">Disconnected</span>
      </div>
    </div>

    <div class="meter-wrap">
      <div class="meter-label">
        <span>Input Level</span>
        <span id="rateInfo">48 kHz mono</span>
      </div>
      <div class="meter-track">
        <div id="meterFill" class="meter-fill"></div>
      </div>
    </div>

    <button id="toggleBtn" class="btn" type="button">Start Mic</button>
    <button id="dimBtn" class="btn-secondary" type="button" disabled>Dim Screen (AMOLED)</button>
    <div id="errBox" class="err-box"></div>

    <p class="hint">
      Noise suppression &amp; echo cancellation enabled.<br />
      Use Dim Screen to save battery without pausing audio.
    </p>
  </main>

  <script>
    (() => {
      const TARGET_RATE = 48000;
      const params = new URLSearchParams(window.location.search);
      const token = params.get("token") || "";

      const dotEl = document.getElementById("dot");
      const statusEl = document.getElementById("statusText");
      const meterFillEl = document.getElementById("meterFill");
      const rateInfoEl = document.getElementById("rateInfo");
      const toggleBtn = document.getElementById("toggleBtn");
      const dimBtn = document.getElementById("dimBtn");
      const dimOverlay = document.getElementById("dimOverlay");
      const errBox = document.getElementById("errBox");

      let running = false;
      let ws = null;
      let reconnectTimer = null;
      let reconnectDelay = 800;
      let mediaStream = null;
      let audioCtx = null;
      let sourceNode = null;
      let processorNode = null;
      let workletNode = null;
      let zeroGain = null;
      let workletUrl = null;
      let wakeLock = null;

      function setStatus(kind, text) {
        dotEl.className = "dot" + (kind ? " " + kind : "");
        statusEl.textContent = text;
      }

      function showError(msg) {
        if (!msg) {
          errBox.textContent = "";
          errBox.classList.remove("visible");
          return;
        }
        errBox.textContent = msg;
        errBox.classList.add("visible");
      }

      function setButton(active) {
        if (active) {
          toggleBtn.textContent = "Stop Mic";
          toggleBtn.classList.add("stop");
        } else {
          toggleBtn.textContent = "Start Mic";
          toggleBtn.classList.remove("stop");
        }
      }

      function floatToPcm16(input, inputRate) {
        let samples = input;
        if (inputRate !== TARGET_RATE) {
          const ratio = inputRate / TARGET_RATE;
          const outLen = Math.max(1, Math.round(input.length / ratio));
          const resampled = new Float32Array(outLen);
          for (let i = 0; i < outLen; i++) {
            const pos = i * ratio;
            const idx = Math.floor(pos);
            const frac = pos - idx;
            const s0 = input[idx] || 0;
            const s1 = input[Math.min(idx + 1, input.length - 1)] || 0;
            resampled[i] = s0 + (s1 - s0) * frac;
          }
          samples = resampled;
        }

        const buf = new ArrayBuffer(samples.length * 2);
        const view = new DataView(buf);
        let sumSq = 0;
        for (let i = 0; i < samples.length; i++) {
          const s = Math.max(-1, Math.min(1, samples[i]));
          sumSq += s * s;
          view.setInt16(i * 2, s < 0 ? s * 0x8000 : s * 0x7fff, true);
        }
        const rms = Math.sqrt(sumSq / samples.length);
        return { buf, rms };
      }

      function handleAudioSamples(samples, sampleRate) {
        const { buf, rms } = floatToPcm16(samples, sampleRate);
        const pct = Math.min(100, Math.round(rms * 320));
        meterFillEl.style.width = pct + "%";

        if (ws && ws.readyState === WebSocket.OPEN && ws.bufferedAmount < 65536) {
          ws.send(buf);
        }
      }

      function connectWebSocket() {
        if (!running) return;
        clearTimeout(reconnectTimer);

        const wsProto = window.location.protocol === "https:" ? "wss:" : "ws:";
        const wsUrl = wsProto + "//" + window.location.host + "/ws?token=" + encodeURIComponent(token);
        setStatus("connecting", "Connecting...");

        const socket = new WebSocket(wsUrl);
        socket.binaryType = "arraybuffer";
        ws = socket;

        socket.onopen = () => {
          if (ws !== socket) return;
          reconnectDelay = 800;
          showError("");
          setStatus("live", "Streaming to PC");
        };

        socket.onclose = (ev) => {
          if (ws !== socket) return;
          ws = null;
          if (!running) {
            setStatus("", "Disconnected");
            return;
          }
          if (ev.code === 4000 || ev.code === 4001 || ev.code === 4003) {
            stopMic(ev.reason || "Session ended by PC");
            return;
          }
          setStatus("connecting", "Reconnecting...");
          reconnectTimer = setTimeout(connectWebSocket, reconnectDelay);
          reconnectDelay = Math.min(reconnectDelay * 1.5, 4000);
        };

        socket.onerror = () => {
          // Close handler will trigger reconnect if still running.
        };
      }

      async function setupAudioPipeline(stream) {
        const AudioCtx = window.AudioContext || window.webkitAudioContext;
        audioCtx = new AudioCtx({ sampleRate: TARGET_RATE });
        if (audioCtx.state === "suspended") {
          await audioCtx.resume();
        }

        const actualRate = audioCtx.sampleRate;
        rateInfoEl.textContent = (actualRate === TARGET_RATE)
          ? "48 kHz mono"
          : (actualRate / 1000).toFixed(1) + " -> 48 kHz";

        sourceNode = audioCtx.createMediaStreamSource(stream);
        zeroGain = audioCtx.createGain();
        zeroGain.gain.value = 0;

        if (audioCtx.audioWorklet && window.Blob && window.URL) {
          try {
            const workletCode = \`
              class PcmCaptureProcessor extends AudioWorkletProcessor {
                constructor() {
                  super();
                  this._buf = new Float32Array(1024);
                  this._off = 0;
                }
                process(inputs) {
                  const input = inputs[0];
                  if (!input || !input[0]) return true;
                  const ch = input[0];
                  let i = 0;
                  while (i < ch.length) {
                    const take = Math.min(ch.length - i, this._buf.length - this._off);
                    this._buf.set(ch.subarray(i, i + take), this._off);
                    this._off += take;
                    i += take;
                    if (this._off >= this._buf.length) {
                      this.port.postMessage(this._buf);
                      this._buf = new Float32Array(1024);
                      this._off = 0;
                    }
                  }
                  return true;
                }
              }
              registerProcessor("pcm-capture-processor", PcmCaptureProcessor);
            \`;
            workletUrl = URL.createObjectURL(new Blob([workletCode], { type: "application/javascript" }));
            await audioCtx.audioWorklet.addModule(workletUrl);
            workletNode = new AudioWorkletNode(audioCtx, "pcm-capture-processor", {
              numberOfInputs: 1,
              numberOfOutputs: 1,
              channelCount: 1,
            });
            workletNode.port.onmessage = (ev) => {
              if (!running) return;
              handleAudioSamples(ev.data, actualRate);
            };
            sourceNode.connect(workletNode);
            workletNode.connect(zeroGain);
            zeroGain.connect(audioCtx.destination);
            return;
          } catch {
            // Fall back to ScriptProcessorNode below.
          }
        }

        processorNode = audioCtx.createScriptProcessor(1024, 1, 1);
        processorNode.onaudioprocess = (ev) => {
          if (!running) return;
          const ch = ev.inputBuffer.getChannelData(0);
          handleAudioSamples(ch, actualRate);
        };
        sourceNode.connect(processorNode);
        processorNode.connect(zeroGain);
        zeroGain.connect(audioCtx.destination);
      }

      async function requestWakeLock() {
        try {
          if ("wakeLock" in navigator) {
            wakeLock = await navigator.wakeLock.request("screen");
          }
        } catch {
          // Wake lock is optional.
        }
      }

      function releaseWakeLock() {
        if (wakeLock) {
          wakeLock.release().catch(() => {});
          wakeLock = null;
        }
      }

      async function startMic() {
        if (running) return;
        showError("");

        if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
          setStatus("error", "Unsupported");
          showError("Microphone API requires HTTPS. Make sure you accepted the local certificate.");
          return;
        }

        running = true;
        setButton(true);
        setStatus("connecting", "Requesting mic...");

        try {
          mediaStream = await navigator.mediaDevices.getUserMedia({
            audio: {
              channelCount: 1,
              echoCancellation: true,
              noiseSuppression: true,
              autoGainControl: true,
            },
            video: false,
          });

          await setupAudioPipeline(mediaStream);
          await requestWakeLock();
          connectWebSocket();
        } catch (err) {
          stopMic(err && err.message ? err.message : "Microphone permission denied");
        }
      }

      function stopMic(errorMsg) {
        running = false;
        clearTimeout(reconnectTimer);
        reconnectTimer = null;

        if (ws) {
          const s = ws;
          ws = null;
          try { s.close(1000, "User stopped"); } catch {}
        }

        if (workletNode) {
          try { workletNode.disconnect(); } catch {}
          workletNode = null;
        }
        if (processorNode) {
          try { processorNode.disconnect(); } catch {}
          processorNode = null;
        }
        if (sourceNode) {
          try { sourceNode.disconnect(); } catch {}
          sourceNode = null;
        }
        if (zeroGain) {
          try { zeroGain.disconnect(); } catch {}
          zeroGain = null;
        }
        if (audioCtx) {
          audioCtx.close().catch(() => {});
          audioCtx = null;
        }
        if (workletUrl) {
          URL.revokeObjectURL(workletUrl);
          workletUrl = null;
        }
        if (mediaStream) {
          for (const track of mediaStream.getTracks()) {
            try { track.stop(); } catch {}
          }
          mediaStream = null;
        }

        releaseWakeLock();
        dimOverlay.classList.remove("visible");
        dimBtn.disabled = true;
        meterFillEl.style.width = "0%";
        setButton(false);

        if (errorMsg) {
          setStatus("error", "Stopped");
          showError(errorMsg);
        } else {
          setStatus("", "Disconnected");
          showError("");
        }
      }

      dimBtn.addEventListener("click", () => {
        if (!running) return;
        dimOverlay.classList.add("visible");
        requestWakeLock();
      });

      dimOverlay.addEventListener("click", () => {
        dimOverlay.classList.remove("visible");
      });

      document.addEventListener("visibilitychange", () => {
        if (document.visibilityState === "visible" && running) {
          requestWakeLock();
          if (audioCtx && audioCtx.state === "suspended") {
            audioCtx.resume().catch(() => {});
          }
        }
      });

      toggleBtn.addEventListener("click", () => {
        if (running) {
          stopMic("");
        } else {
          startMic().then(() => {
            if (running) dimBtn.disabled = false;
          });
        }
      });

      window.addEventListener("pagehide", () => {
        if (running) stopMic("");
      });
    })();
  </script>
</body>
</html>
`;
}

function getStatus() {
  return {
    active: state.active,
    streaming: state.streaming,
    muted: state.muted,
    url: state.url,
    lanIp: state.lanIp,
    port: MEDIA_PORT,
    qrPath: state.qrUpdatedAt ? QR_PATH : null,
    qrUpdatedAt: state.qrUpdatedAt,
    clientIp: state.clientIp,
  };
}

function disconnectActiveWs(code = 4001, reason = "Session closed") {
  if (state.activeWs) {
    const ws = state.activeWs;
    state.activeWs = null;
    state.streaming = false;
    state.clientIp = null;
    try {
      ws.close(code, reason);
    } catch {
      // Ignore close errors.
    }
  }
}

async function startMediaServer(tlsCreds) {
  const html = getMobileHtml();

  const server = https.createServer(tlsCreds, (req, res) => {
    const { pathname, token } = extractToken(req.url || "");
    if (req.method !== "GET" || pathname !== "/") {
      res.writeHead(404, { "Content-Type": "text/plain; charset=utf-8" });
      res.end("Not Found");
      return;
    }

    if (!constantTimeTokenMatch(token, state.token)) {
      res.writeHead(403, { "Content-Type": "text/plain; charset=utf-8" });
      res.end("Forbidden");
      return;
    }

    res.writeHead(200, {
      "Content-Type": "text/html; charset=utf-8",
      "Cache-Control": "no-store",
    });
    res.end(html);
  });

  const wss = new WebSocketServer({
    noServer: true,
    maxPayload: MAX_CHUNK_BYTES,
  });

  server.on("upgrade", (req, socket, head) => {
    const { pathname, token } = extractToken(req.url || "");
    if (pathname !== "/ws" || !constantTimeTokenMatch(token, state.token)) {
      socket.write("HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n");
      socket.destroy();
      return;
    }

    wss.handleUpgrade(req, socket, head, (ws) => {
      wss.emit("connection", ws, req);
    });
  });

  wss.on("connection", (ws, req) => {
    // Only allow one active phone connection at a time.
    if (state.activeWs && state.activeWs !== ws) {
      try {
        state.activeWs.close(4000, "Replaced by new connection");
      } catch {
        // Ignore close errors.
      }
    }

    state.activeWs = ws;
    state.streaming = true;
    state.clientIp = normalizeClientIp(req.socket.remoteAddress);
    log(`Phone connected from ${state.clientIp}`);

    ws.on("message", (data, isBinary) => {
      if (!isBinary || state.activeWs !== ws) return;
      if (state.muted) return;

      const buf = Buffer.isBuffer(data) ? data : Buffer.from(data);
      if (buf.length === 0 || buf.length > MAX_CHUNK_BYTES) return;

      if (!state.pwCat || state.pwCat.killed || state.pwCat.exitCode !== null) {
        if (state.active) startPwCat();
        return;
      }

      const stdin = state.pwCat.stdin;
      if (
        stdin &&
        !stdin.destroyed &&
        stdin.writable &&
        !stdin.writableNeedDrain &&
        stdin.writableLength < MAX_STDIN_BACKLOG_BYTES
      ) {
        stdin.write(buf);
      }
    });

    ws.on("close", () => {
      if (state.activeWs === ws) {
        state.activeWs = null;
        state.streaming = false;
        state.clientIp = null;
        log("Phone disconnected");
      }
    });

    ws.on("error", (err) => {
      logError("WebSocket error:", err.message);
    });
  });

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(MEDIA_PORT, MEDIA_HOST, () => {
      server.removeListener("error", reject);
      resolve();
    });
  });

  state.httpsServer = server;
  state.wss = wss;
  log(`HTTPS + WSS listening on https://${MEDIA_HOST}:${MEDIA_PORT}`);
}

async function stopMediaServer() {
  disconnectActiveWs(4001, "Server stopped");

  if (state.wss) {
    const wss = state.wss;
    state.wss = null;
    await new Promise((resolve) => wss.close(() => resolve()));
  }

  if (state.httpsServer) {
    const server = state.httpsServer;
    state.httpsServer = null;
    if (typeof server.closeAllConnections === "function") {
      server.closeAllConnections();
    }
    await new Promise((resolve) => server.close(() => resolve()));
  }
}

async function startService() {
  if (state.active) {
    return getStatus();
  }

  const lanIp = await detectLanIp();
  const tlsCreds = await ensureTlsCert(lanIp);
  const token = crypto.randomBytes(16).toString("hex");
  const url = `https://${lanIp}:${MEDIA_PORT}/?token=${token}`;

  state.lanIp = lanIp;
  state.token = token;
  state.url = url;
  state.muted = false;
  state.active = true;

  try {
    await startVirtualMic();
    await startMediaServer(tlsCreds);
    await generateQr(url);
  } catch (err) {
    state.active = false;
    state.token = null;
    state.url = null;
    await stopMediaServer().catch(() => {});
    await stopVirtualMic().catch(() => {});
    throw err;
  }

  return getStatus();
}

async function stopService() {
  state.active = false;
  state.token = null;
  state.url = null;
  state.streaming = false;
  state.clientIp = null;
  state.muted = false;

  await stopMediaServer();
  await stopVirtualMic();

  return getStatus();
}

async function rotateToken() {
  if (!state.active) {
    return getStatus();
  }

  disconnectActiveWs(4003, "Token rotated");
  const token = crypto.randomBytes(16).toString("hex");
  const url = `https://${state.lanIp}:${MEDIA_PORT}/?token=${token}`;
  state.token = token;
  state.url = url;
  await generateQr(url);
  return getStatus();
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

const controlServer = http.createServer(async (req, res) => {
  const pathname = (req.url || "/").split("?")[0];

  try {
    if (req.method === "GET" && pathname === "/status") {
      sendJson(res, 200, getStatus());
      return;
    }

    if (req.method === "POST" && pathname === "/start") {
      const status = await enqueue(() => startService());
      sendJson(res, 200, status);
      return;
    }

    if (req.method === "POST" && pathname === "/stop") {
      const status = await enqueue(() => stopService());
      sendJson(res, 200, status);
      return;
    }

    if (req.method === "POST" && pathname === "/mute") {
      state.muted = !state.muted;
      sendJson(res, 200, getStatus());
      return;
    }

    if (req.method === "POST" && pathname === "/rotate") {
      const status = await enqueue(() => rotateToken());
      sendJson(res, 200, status);
      return;
    }

    sendJson(res, 404, { error: "not_found" });
  } catch (err) {
    logError(`Control request ${req.method} ${pathname} failed:`, err);
    sendJson(res, 500, { error: err.message || "internal_error" });
  }
});

async function shutdown(signal) {
  log(`Received ${signal}, shutting down...`);
  try {
    await enqueue(() => stopService());
  } catch (err) {
    logError("Error during shutdown cleanup:", err.message);
  }
  controlServer.close(() => {
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 2000).unref();
}

process.on("SIGINT", () => shutdown("SIGINT"));
process.on("SIGTERM", () => shutdown("SIGTERM"));

await ensureDirs();
controlServer.listen(CONTROL_PORT, CONTROL_HOST, () => {
  log(`Control API listening on http://${CONTROL_HOST}:${CONTROL_PORT}`);
});
