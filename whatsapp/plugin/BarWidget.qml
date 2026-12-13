import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Api.js" as Api

// Bar indicator and host widget for the WhatsApp interactive chat panel.
BarWidget {
  id: root
  moduleName: "gonzidesing.whatsapp"

  // State exposed on the bar widget root (avoiding Item property collisions).
  property int unreadTotal: 0
  property string connectionState: "offline"
  property string qrPath: ""
  property double qrUpdatedAt: 0
  property string phone: ""
  property string playingAudioPath: ""
  property bool daemonReachable: false
  property bool statusRequestActive: false
  property bool pollingEnabled: true

  property var _activeStatusReq: null

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  readonly property string glyph: "\u{F05A3}"
  readonly property string displayText: root.unreadTotal > 0
    ? (root.glyph + " " + Commons.I18n.formatNumber(root.unreadTotal))
    : root.glyph

  readonly property string rawTooltip: {
    if (!root.daemonReachable || root.connectionState === "offline")
      return strings.t("tooltip.offline")
    if (root.connectionState === "connecting")
      return strings.t("tooltip.connecting")
    if (root.connectionState === "qr")
      return strings.t("tooltip.qr")
    if (root.connectionState === "disconnected")
      return strings.t("tooltip.disconnected")
    if (root.unreadTotal > 0)
      return strings.tn("tooltip.unread", root.unreadTotal)
        .arg(Commons.I18n.formatNumber(root.unreadTotal))
    return strings.t("tooltip.connected")
  }

  // ---- Panel lifecycle contract expected by Bar.findPanelWidget.
  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  function open() {
    pollStatus()
    if (panelLoader.item) panelLoader.item.open()
  }

  function close() {
    if (panelLoader.item) panelLoader.item.close()
  }

  function togglePanel() {
    pollStatus()
    if (panelLoader.item) panelLoader.item.toggle()
  }

  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
  }

  function abortStatusRequest() {
    statusTimeout.stop()
    if (_activeStatusReq) {
      var req = _activeStatusReq
      _activeStatusReq = null
      req.abort()
    }
    statusRequestActive = false
  }

  function markOffline() {
    var wasReachable = root.daemonReachable
    root.daemonReachable = false
    root.connectionState = "offline"
    if (wasReachable) {
      root.unreadTotal = 0
      root.qrPath = ""
      root.qrUpdatedAt = 0
      root.phone = ""
      root.playingAudioPath = ""
    }
  }

  function pollStatus() {
    if (statusRequestActive) return
    statusRequestActive = true
    statusTimeout.restart()

    _activeStatusReq = Api.sendJsonRequest(
      "GET",
      "/status",
      null,
      function(payload) {
        statusTimeout.stop()
        root._activeStatusReq = null
        root.statusRequestActive = false

        var parsed = Api.parseStatus(payload)
        root.daemonReachable = true
        root.connectionState = parsed.state
        root.unreadTotal = parsed.unreadTotal
        root.qrPath = parsed.qrPath
        root.qrUpdatedAt = parsed.qrUpdatedAt
        root.phone = parsed.phone
        root.playingAudioPath = parsed.playingAudioPath
      },
      function() {
        statusTimeout.stop()
        root._activeStatusReq = null
        root.statusRequestActive = false
        root.markOffline()
      }
    )
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()
  onSettingsChanged: injectPanel()
  onPollingEnabledChanged: if (!pollingEnabled) abortStatusRequest()

  Component.onDestruction: abortStatusRequest()

  Timer {
    id: initialPollTimer
    interval: 400
    repeat: false
    running: root.pollingEnabled
    onTriggered: root.pollStatus()
  }

  Timer {
    id: statusTimer
    interval: 5000
    repeat: true
    running: root.pollingEnabled
    onTriggered: root.pollStatus()
  }

  Timer {
    id: statusTimeout
    interval: 3000
    repeat: false
    onTriggered: {
      root.abortStatusRequest()
      root.markOffline()
    }
  }

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  ShellIpc {
    target: "gonzidesing.whatsapp"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.togglePanel() }
    function refresh(): void { root.pollStatus() }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.displayText
    active: root.unreadTotal > 0
    tooltipText: Api.neutralizeMarkup(root.rawTooltip)

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.LeftButton) {
        root.togglePanel()
      } else if (mouseButton === Qt.RightButton) {
        root.pollStatus()
      }
    }
  }
}
