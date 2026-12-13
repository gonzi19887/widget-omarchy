.pragma library

var BASE_URL = "http://127.0.0.1:47821"
var MAX_RESPONSE_BYTES = 2 * 1024 * 1024
var MAX_CHATS = 200
var MAX_MESSAGES = 200
var MAX_TEXT_LEN = 4000
var MAX_NAME_LEN = 160
var MAX_JID_LEN = 256
var MAX_PATH_LEN = 1024
var MAX_IMAGE_PATH_LEN = 512

function clampString(value, maxLen) {
  if (value === undefined || value === null) return ""
  var str = String(value)
  if (str.length > maxLen) return str.slice(0, maxLen)
  return str
}

function singleLine(value, maxLen) {
  return clampString(value, maxLen).replace(/[\r\n\t]+/g, " ").trim()
}

// Neutralize HTML/markup-shaped characters before passing dynamic text to any
// shared tooltip or component whose internal Text format we do not control.
function neutralizeMarkup(value, maxLen) {
  var str = clampString(value, maxLen || 240)
  return str
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
}

function safeTimestampMs(ts) {
  var num = Number(ts)
  if (!isFinite(num) || num <= 0) return 0
  return num < 1000000000000 ? num * 1000 : num
}

function safeInt(value) {
  var num = parseInt(value, 10)
  return isFinite(num) && num > 0 ? num : 0
}

function safeImagePath(value) {
  if (typeof value !== "string") return ""
  var trimmed = value.trim()
  if (trimmed.length === 0 || trimmed.length > MAX_IMAGE_PATH_LEN) return ""
  if (trimmed.charAt(0) !== "/") return ""
  if (/[\0\r\n]/.test(trimmed)) return ""
  return trimmed
}

function safeAudioPath(value) {
  return safeImagePath(value)
}

function safeDurationSeconds(value) {
  if (value === undefined || value === null || value === "") return 0
  var num = Math.floor(Number(value))
  if (!isFinite(num) || num <= 0) return 0
  return num > 3600 ? 3600 : num
}

function formatDuration(seconds) {
  var total = safeDurationSeconds(seconds)
  var mins = Math.floor(total / 60)
  var secs = total % 60
  return mins + ":" + (secs < 10 ? "0" : "") + secs
}

function fileNameFromPath(path) {
  var clean = safeImagePath(path)
  if (clean === "") return ""
  var idx = clean.lastIndexOf("/")
  var name = idx >= 0 ? clean.slice(idx + 1) : clean
  return singleLine(name, 120)
}

function normalizeState(value) {
  var s = String(value || "").toLowerCase()
  if (s === "connecting" || s === "qr" || s === "connected" || s === "disconnected") return s
  return "offline"
}

function parseStatus(raw) {
  var data = raw && typeof raw === "object" ? raw : {}
  return {
    state: normalizeState(data.state),
    unreadTotal: safeInt(data.unreadTotal),
    qrPath: clampString(data.qrPath, MAX_PATH_LEN),
    qrUpdatedAt: safeTimestampMs(data.qrUpdatedAt),
    phone: singleLine(data.phone, 64),
    playingAudioPath: safeAudioPath(data.playingAudioPath)
  }
}

function parseChats(raw) {
  var list = raw && Array.isArray(raw.chats) ? raw.chats : []
  var count = Math.min(list.length, MAX_CHATS)
  var out = []
  for (var i = 0; i < count; i++) {
    var item = list[i]
    if (!item || typeof item !== "object") continue
    var jid = clampString(item.jid, MAX_JID_LEN).trim()
    if (jid === "") continue
    out.push({
      jid: jid,
      name: singleLine(item.name || jid, MAX_NAME_LEN),
      lastMessage: singleLine(item.lastMessage, 300),
      timestamp: safeTimestampMs(item.timestamp),
      unreadCount: safeInt(item.unreadCount),
      isGroup: item.isGroup === true
    })
  }
  return out
}

function parseMessages(raw) {
  var list = raw && Array.isArray(raw.messages) ? raw.messages : []
  var start = list.length > MAX_MESSAGES ? list.length - MAX_MESSAGES : 0
  var out = []
  for (var i = start; i < list.length; i++) {
    var item = list[i]
    if (!item || typeof item !== "object") continue
    out.push({
      id: clampString(item.id, 128),
      fromMe: item.fromMe === true,
      sender: singleLine(item.sender, MAX_NAME_LEN),
      text: clampString(item.text, MAX_TEXT_LEN),
      imagePath: safeImagePath(item.imagePath),
      audioPath: safeAudioPath(item.audioPath),
      audioDuration: safeDurationSeconds(item.audioDuration),
      timestamp: safeTimestampMs(item.timestamp)
    })
  }
  return out
}

function formatChatTime(ts, locale, yesterdayLabel) {
  var ms = safeTimestampMs(ts)
  if (ms <= 0) return ""
  var date = new Date(ms)
  if (isNaN(date.getTime())) return ""

  var now = new Date()
  var sameDay = date.getFullYear() === now.getFullYear()
    && date.getMonth() === now.getMonth()
    && date.getDate() === now.getDate()
  if (sameDay) return date.toLocaleString(locale, "HH:mm")

  var yest = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1)
  var isYesterday = date.getFullYear() === yest.getFullYear()
    && date.getMonth() === yest.getMonth()
    && date.getDate() === yest.getDate()
  if (isYesterday) return yesterdayLabel || "Yesterday"

  if (date.getFullYear() === now.getFullYear())
    return date.toLocaleString(locale, "d MMM")
  return date.toLocaleString(locale, "dd/MM/yy")
}

function formatMessageTime(ts, locale) {
  var ms = safeTimestampMs(ts)
  if (ms <= 0) return ""
  var date = new Date(ms)
  if (isNaN(date.getTime())) return ""
  return date.toLocaleString(locale, "HH:mm")
}

function buildQrUrl(qrPath, qrUpdatedAt) {
  var cleaned = clampString(qrPath, MAX_PATH_LEN).trim()
  if (cleaned === "") return ""
  var prefix = cleaned.indexOf("file://") === 0 ? cleaned : ("file://" + cleaned)
  var stamp = Math.floor(safeTimestampMs(qrUpdatedAt))
  return stamp > 0 ? (prefix + "?t=" + stamp) : prefix
}

function sendJsonRequest(method, path, body, onSuccess, onError, timeoutMs) {
  var xhr = new XMLHttpRequest()
  var settled = false

  function fail(reason, payload) {
    if (settled) return
    settled = true
    if (onError) onError(reason, payload)
  }

  function succeed(payload) {
    if (settled) return
    settled = true
    if (onSuccess) onSuccess(payload)
  }

  xhr.onreadystatechange = function() {
    if (xhr.readyState !== XMLHttpRequest.DONE) return
    if (settled) return
    if (xhr.status >= 200 && xhr.status < 300) {
      var rawText = xhr.responseText || ""
      if (rawText.length > MAX_RESPONSE_BYTES) {
        fail("Response exceeded size limit", null)
        return
      }
      if (rawText.trim() === "") {
        succeed({})
        return
      }
      try {
        succeed(JSON.parse(rawText))
      } catch (e) {
        fail("Invalid JSON response", null)
      }
    } else {
      var errPayload = null
      try {
        if (xhr.responseText && xhr.responseText.length <= MAX_RESPONSE_BYTES) {
          errPayload = JSON.parse(xhr.responseText)
        }
      } catch (e) {}
      fail("HTTP " + xhr.status, errPayload)
    }
  }

  xhr.onerror = function() {
    fail("Network error", null)
  }

  xhr.open(method, BASE_URL + path)
  if (timeoutMs && timeoutMs > 0) {
    try {
      xhr.timeout = timeoutMs
      xhr.ontimeout = function() {
        fail("Request timed out", null)
      }
    } catch (e) {}
  }
  xhr.setRequestHeader("Accept", "application/json")
  if (body !== null && body !== undefined) {
    xhr.setRequestHeader("Content-Type", "application/json")
    xhr.send(JSON.stringify(body))
  } else {
    xhr.send()
  }

  return {
    abort: function() {
      if (settled) return
      settled = true
      try { xhr.abort() } catch (e) {}
    }
  }
}

function sendImage(jid, path, caption, cb) {
  var cleanPath = safeImagePath(path)
  return sendJsonRequest(
    "POST",
    "/send-image",
    {
      jid: clampString(jid, MAX_JID_LEN).trim(),
      path: cleanPath,
      caption: clampString(caption, MAX_TEXT_LEN)
    },
    function(payload) {
      if (cb) cb(null, payload)
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    30000
  )
}

function pickImage(cb) {
  return sendJsonRequest(
    "POST",
    "/pick-image",
    {},
    function(payload) {
      if (!cb) return
      if (payload && payload.ok) {
        var cleanPath = safeImagePath(payload.path)
        cb(null, { ok: cleanPath !== "", path: cleanPath, cancelled: false })
      } else {
        cb(null, { ok: false, path: "", cancelled: !!(payload && payload.cancelled) })
      }
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    125000
  )
}

function clipboardImage(cb) {
  return sendJsonRequest(
    "POST",
    "/clipboard-image",
    {},
    function(payload) {
      if (!cb) return
      if (payload && payload.ok) {
        var cleanPath = safeImagePath(payload.path)
        cb(null, { ok: cleanPath !== "", path: cleanPath, size: safeInt(payload.size), error: "" })
      } else {
        cb(null, {
          ok: false,
          path: "",
          size: 0,
          error: clampString(payload && payload.error, 64)
        })
      }
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    5000
  )
}

function copyImage(path, cb) {
  var cleanPath = safeImagePath(path)
  return sendJsonRequest(
    "POST",
    "/copy-image",
    { path: cleanPath },
    function(payload) {
      if (cb) cb(null, payload)
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    5000
  )
}

function openImage(path, cb) {
  var cleanPath = safeImagePath(path)
  return sendJsonRequest(
    "POST",
    "/open-image",
    { path: cleanPath },
    function(payload) {
      if (cb) cb(null, payload)
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    5000
  )
}

function playAudio(path, cb) {
  var cleanPath = safeAudioPath(path)
  return sendJsonRequest(
    "POST",
    "/play-audio",
    { path: cleanPath },
    function(payload) {
      if (!cb) return
      cb(null, {
        ok: !!(payload && payload.ok),
        playing: !!(payload && payload.playing),
        path: safeAudioPath(payload && payload.path)
      })
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    5000
  )
}

function stopAudio(cb) {
  return sendJsonRequest(
    "POST",
    "/stop-audio",
    {},
    function(payload) {
      if (!cb) return
      cb(null, {
        ok: !!(payload && payload.ok),
        playing: false
      })
    },
    function(err, payload) {
      if (cb) cb(err, payload || null)
    },
    5000
  )
}
