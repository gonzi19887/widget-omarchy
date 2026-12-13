import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "gonzidesing.web-mic"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool active: false
  property bool streaming: false
  property bool muted: false
  property string url: ""
  property string lanIp: ""
  property int port: 0
  property string qrPath: ""
  property double qrUpdatedAt: 0
  property string clientIp: ""

  property bool popupOpen: false
  property bool busy: false
  property bool pollingEnabled: true
  property bool daemonOffline: false
  property string errorKey: ""
  property int errorHttpCode: 0

  property var pollXhr: null
  property var actionXhr: null

  readonly property string apiBase: "http://127.0.0.1:47823"
  readonly property int maxResponseBytes: 16384

  readonly property string qrSource: {
    if (!root.qrPath) return ""
    if (root.qrPath.indexOf("/") !== 0 || root.qrPath.indexOf("..") !== -1) return ""
    return "file://" + root.qrPath + "?t=" + Math.floor(root.qrUpdatedAt)
  }

  readonly property string errorText: {
    if (root.errorKey === "error.httpStatus") return strings.t("error.httpStatus").arg(root.errorHttpCode)
    if (root.errorKey !== "") return strings.t(root.errorKey)
    if (root.daemonOffline) return strings.t("error.offline")
    return ""
  }

  function close() {
    popupOpen = false
  }

  function neutralizeMarkup(value) {
    return String(value || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/[\r\n]+/g, " ")
      .trim()
  }

  function applyStatus(data) {
    if (!data || typeof data !== "object") return false
    root.active = Boolean(data.active)
    root.streaming = Boolean(data.streaming)
    root.muted = Boolean(data.muted)
    root.url = typeof data.url === "string" ? data.url.slice(0, 512) : ""
    root.lanIp = typeof data.lanIp === "string" ? data.lanIp.slice(0, 128) : ""
    var parsedPort = Number(data.port)
    root.port = (isFinite(parsedPort) && parsedPort >= 0 && parsedPort <= 65535) ? Math.floor(parsedPort) : 0
    root.qrPath = typeof data.qrPath === "string" ? data.qrPath.slice(0, 512) : ""
    var parsedTs = typeof data.qrUpdatedAt === "number" ? data.qrUpdatedAt : Date.parse(String(data.qrUpdatedAt || ""))
    root.qrUpdatedAt = (isFinite(parsedTs) && parsedTs >= 0) ? Math.floor(parsedTs) : 0
    root.clientIp = typeof data.clientIp === "string" ? data.clientIp.slice(0, 128) : ""
    root.daemonOffline = false
    root.errorKey = ""
    root.errorHttpCode = 0
    return true
  }

  function handleResponse(xhr, isAction) {
    if (isAction) {
      actionTimeoutTimer.stop()
      root.actionXhr = null
      root.busy = false
    } else {
      pollTimeoutTimer.stop()
      root.pollXhr = null
    }

    if (xhr.status === 0) {
      root.daemonOffline = true
      if (root.errorKey === "") root.errorKey = "error.offline"
      return
    }

    if (xhr.status < 200 || xhr.status >= 300) {
      root.daemonOffline = false
      root.errorKey = "error.httpStatus"
      root.errorHttpCode = xhr.status
      return
    }

    var body = String(xhr.responseText || "")
    if (body.length === 0 || body.length > root.maxResponseBytes) {
      root.daemonOffline = false
      root.errorKey = "error.invalidResponse"
      return
    }

    try {
      var parsed = JSON.parse(body)
      if (!root.applyStatus(parsed)) {
        root.daemonOffline = false
        root.errorKey = "error.invalidResponse"
      }
    } catch (e) {
      root.daemonOffline = false
      root.errorKey = "error.invalidResponse"
    }
  }

  function fetchStatus() {
    if (root.pollXhr !== null) return
    var xhr = new XMLHttpRequest()
    root.pollXhr = xhr
    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      if (root.pollXhr !== xhr) return
      root.handleResponse(xhr, false)
    }
    xhr.open("GET", root.apiBase + "/status")
    xhr.setRequestHeader("Accept", "application/json")
    pollTimeoutTimer.restart()
    xhr.send()
  }

  function postAction(endpoint) {
    if (root.actionXhr !== null) return
    root.busy = true
    root.errorKey = ""
    root.errorHttpCode = 0
    var xhr = new XMLHttpRequest()
    root.actionXhr = xhr
    xhr.onreadystatechange = function() {
      if (xhr.readyState !== XMLHttpRequest.DONE) return
      if (root.actionXhr !== xhr) return
      root.handleResponse(xhr, true)
    }
    xhr.open("POST", root.apiBase + endpoint)
    xhr.setRequestHeader("Accept", "application/json")
    actionTimeoutTimer.restart()
    xhr.send()
  }

  Component.onDestruction: {
    pollTimeoutTimer.stop()
    actionTimeoutTimer.stop()
    if (root.pollXhr !== null) {
      var px = root.pollXhr
      root.pollXhr = null
      px.abort()
    }
    if (root.actionXhr !== null) {
      var ax = root.actionXhr
      root.actionXhr = null
      ax.abort()
    }
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Timer {
    id: pollTimer
    interval: (root.popupOpen || root.active) ? 3000 : 8000
    running: root.pollingEnabled
    repeat: true
    triggeredOnStart: true
    onTriggered: root.fetchStatus()
  }

  Timer {
    id: pollTimeoutTimer
    interval: 4000
    repeat: false
    onTriggered: {
      if (root.pollXhr !== null) {
        var xhr = root.pollXhr
        root.pollXhr = null
        xhr.abort()
        root.daemonOffline = true
        root.errorKey = "error.timeout"
      }
    }
  }

  Timer {
    id: actionTimeoutTimer
    interval: 8000
    repeat: false
    onTriggered: {
      if (root.actionXhr !== null) {
        var xhr = root.actionXhr
        root.actionXhr = null
        xhr.abort()
        root.busy = false
        root.daemonOffline = true
        root.errorKey = "error.timeout"
      }
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: {
      if (!root.active || root.muted) return "\u{F036D}"
      if (root.streaming) return "\u{F036C}"
      return "\u{F0432}"
    }
    active: root.active && !root.muted
    dimmed: root.busy
    tooltipText: {
      if (root.daemonOffline) return strings.t("tooltip.offline")
      if (!root.active) return strings.t("tooltip.off")
      if (!root.streaming) return strings.t("tooltip.waiting")
      var safeClient = root.neutralizeMarkup(root.clientIp)
      if (root.muted) {
        return safeClient ? strings.t("tooltip.mutedClient").arg(safeClient) : strings.t("tooltip.muted")
      }
      return safeClient ? strings.t("tooltip.liveClient").arg(safeClient) : strings.t("tooltip.live")
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) {
        var willOpen = !root.popupOpen
        root.popupOpen = willOpen
        if (willOpen) {
          if (!root.active) {
            root.postAction("/start")
          } else if (root.pollingEnabled) {
            root.fetchStatus()
          }
        }
      } else if (mouseButton === Qt.RightButton) {
        if (root.streaming) {
          root.postAction("/mute")
        } else {
          root.postAction(root.active ? "/stop" : "/start")
        }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(288))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight)

    ColumnLayout {
      id: contentColumn
      width: parent.width
      spacing: Style.space(10)

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: strings.t("title")
          color: Commons.Color.popups.text
          font.family: Style.font.family
          font.pixelSize: Style.font.subtitle
          font.bold: true
          Layout.fillWidth: true
          elide: Text.ElideRight
        }

        Rectangle {
          id: statusPill
          radius: Style.cornerRadius
          color: {
            if (root.active && !root.muted) return Qt.alpha(Commons.Color.urgent, 0.18)
            return Qt.alpha(Commons.Color.popups.text, 0.08)
          }
          implicitWidth: statusPillText.implicitWidth + Style.space(12)
          implicitHeight: statusPillText.implicitHeight + Style.space(4)

          Behavior on color {
            ColorAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
          }

          Text {
            id: statusPillText
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: {
              if (!root.active) return strings.t("status.off")
              if (root.muted) return strings.t("status.muted")
              if (root.streaming) return strings.t("status.live")
              return strings.t("status.waiting")
            }
            color: (root.active && !root.muted) ? Commons.Color.urgent : Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }

      // QR View (active && !streaming)
      ColumnLayout {
        Layout.fillWidth: true
        visible: root.active && !root.streaming
        spacing: Style.space(8)

        Rectangle {
          Layout.alignment: Qt.AlignHCenter
          implicitWidth: Style.space(212)
          implicitHeight: Style.space(212)
          radius: Style.cornerRadius
          color: "#ffffff"

          Image {
            id: qrImage
            anchors.centerIn: parent
            width: Style.space(196)
            height: Style.space(196)
            source: root.qrSource
            cache: false
            asynchronous: true
            smooth: false
            fillMode: Image.PreserveAspectFit
          }

          Text {
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            visible: qrImage.status !== Image.Ready
            textFormat: Text.PlainText
            text: strings.t("qr.loading")
            color: "#333333"
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
          }
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: strings.t("qr.instructions")
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Rectangle {
          Layout.fillWidth: true
          visible: root.url !== ""
          radius: Style.cornerRadius
          color: Qt.alpha(Commons.Color.popups.text, 0.06)
          implicitHeight: urlText.implicitHeight + Style.space(10)

          Text {
            id: urlText
            anchors.fill: parent
            anchors.margins: Style.space(5)
            textFormat: Text.PlainText
            text: root.url
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.WrapAnywhere
            maximumLineCount: 2
            elide: Text.ElideRight
          }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Button {
            Layout.fillWidth: true
            bordered: true
            enabled: !root.busy
            text: strings.t("action.newQr")
            onClicked: root.postAction("/rotate")
          }

          Button {
            Layout.fillWidth: true
            bordered: true
            active: true
            enabled: !root.busy
            text: strings.t("action.stop")
            onClicked: root.postAction("/stop")
          }
        }
      }

      // Live View (active && streaming)
      ColumnLayout {
        Layout.fillWidth: true
        visible: root.active && root.streaming
        spacing: Style.space(8)

        Rectangle {
          Layout.fillWidth: true
          radius: Style.cornerRadius
          color: Qt.alpha(Commons.Color.popups.text, 0.06)
          implicitHeight: liveInfoCol.implicitHeight + Style.space(16)

          ColumnLayout {
            id: liveInfoCol
            anchors.fill: parent
            anchors.margins: Style.space(8)
            spacing: Style.space(4)

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(6)

              Rectangle {
                width: Style.space(8)
                height: Style.space(8)
                radius: width / 2
                color: root.muted ? Commons.Color.muted : Commons.Color.urgent

                Behavior on color {
                  ColorAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
                }
              }

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.clientIp !== ""
                  ? strings.t("live.connected").arg(root.clientIp)
                  : strings.t("live.connectedUnknown")
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }
            }

            Text {
              Layout.fillWidth: true
              textFormat: Text.PlainText
              text: root.muted ? strings.t("live.mutedHint") : strings.t("live.activeHint")
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }
          }
        }

        Button {
          Layout.fillWidth: true
          bordered: true
          active: root.muted
          enabled: !root.busy
          text: root.muted ? strings.t("action.unmute") : strings.t("action.mute")
          onClicked: root.postAction("/mute")
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Button {
            Layout.fillWidth: true
            bordered: true
            enabled: !root.busy
            text: strings.t("action.newQr")
            onClicked: root.postAction("/rotate")
          }

          Button {
            Layout.fillWidth: true
            bordered: true
            enabled: !root.busy
            text: strings.t("action.stop")
            onClicked: root.postAction("/stop")
          }
        }
      }

      // Stopped View (!active)
      ColumnLayout {
        Layout.fillWidth: true
        visible: !root.active
        spacing: Style.space(8)

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: strings.t("stopped.description")
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }

        Button {
          Layout.fillWidth: true
          bordered: true
          enabled: !root.busy
          text: strings.t("action.startQr")
          onClicked: root.postAction("/start")
        }
      }

      // Inline error / offline banner
      Rectangle {
        Layout.fillWidth: true
        visible: root.errorText !== ""
        radius: Style.cornerRadius
        color: Qt.alpha(Commons.Color.urgent, 0.14)
        implicitHeight: errorBannerText.implicitHeight + Style.space(12)

        Text {
          id: errorBannerText
          anchors.fill: parent
          anchors.margins: Style.space(6)
          textFormat: Text.PlainText
          text: root.errorText
          color: Commons.Color.urgent
          font.family: Style.font.family
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }
}
