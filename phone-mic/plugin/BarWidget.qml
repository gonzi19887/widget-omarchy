import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "gonzidesing.phone-mic"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  property bool running: false
  property bool busy: false
  property bool popupOpen: false
  property bool pollingEnabled: true
  property string device: ""
  property string savedWifi: ""
  property string feedbackMessage: ""
  property bool feedbackIsError: false
  property bool refreshPending: false

  readonly property string scriptPath: Quickshell.env("HOME") + "/.local/bin/phone-mic"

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

  function firstNonEmptyLine(text) {
    var lines = String(text || "").split(/\r?\n/)
    for (var i = 0; i < lines.length; i++) {
      var trimmed = lines[i].trim()
      if (trimmed.length > 0) return trimmed.slice(0, 200)
    }
    return ""
  }

  function parseStatus(output) {
    var nextRunning = false
    var nextDevice = ""
    var nextWifi = ""
    var lines = String(output || "").split(/\r?\n/)
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim()
      if (line.indexOf("status:") === 0) {
        nextRunning = line.slice(7).trim() === "running"
      } else if (line.indexOf("device:") === 0) {
        nextDevice = line.slice(7).trim().slice(0, 128)
      } else if (line.indexOf("saved_wifi:") === 0) {
        nextWifi = line.slice(11).trim().slice(0, 128)
      }
    }
    root.running = nextRunning
    root.device = nextDevice
    root.savedWifi = nextWifi
  }

  function refreshStatus() {
    if (statusProc.running) {
      root.refreshPending = true
      return
    }
    root.refreshPending = false
    statusProc.running = true
  }

  function runAction(subcommand) {
    if (actionProc.running) return
    root.busy = true
    root.feedbackMessage = ""
    root.feedbackIsError = false
    actionProc.capturedOut = ""
    actionProc.capturedErr = ""
    actionProc.command = [root.scriptPath, subcommand]
    actionProc.running = true
  }

  function toggleMic() {
    runAction(root.running ? "stop" : "start")
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process {
    id: statusProc
    command: [root.scriptPath, "status"]
    onRunningChanged: {
      if (!running && root.refreshPending) {
        root.refreshPending = false
        Qt.callLater(root.refreshStatus)
      }
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseStatus(text)
    }
  }

  Process {
    id: actionProc
    property string capturedOut: ""
    property string capturedErr: ""

    stdout: StdioCollector {
      id: actionOut
      waitForEnd: true
      onStreamFinished: actionProc.capturedOut = text
    }

    stderr: StdioCollector {
      id: actionErr
      waitForEnd: true
      onStreamFinished: actionProc.capturedErr = text
    }

    onExited: function(exitCode) {
      Qt.callLater(function() {
        root.busy = false
        var errLine = root.firstNonEmptyLine(actionProc.capturedErr || actionErr.text)
        var outLine = root.firstNonEmptyLine(actionProc.capturedOut || actionOut.text)
        if (exitCode !== 0) {
          root.feedbackIsError = true
          root.feedbackMessage = errLine || outLine || strings.t("message.actionFailed").arg(exitCode)
        } else {
          root.feedbackIsError = false
          root.feedbackMessage = outLine
        }
        root.refreshStatus()
      })
    }
  }

  Timer {
    id: pollTimer
    interval: 5000
    running: root.pollingEnabled
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refreshStatus()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.running ? "\u{F036C}" : "\u{F036D}"
    active: root.running
    dimmed: root.busy
    tooltipText: {
      if (root.running) {
        var dev = root.neutralizeMarkup(root.device)
        return dev ? strings.t("tooltip.active").arg(dev) : strings.t("tooltip.activeNoDevice")
      }
      var wifi = root.neutralizeMarkup(root.savedWifi)
      return wifi ? strings.t("tooltip.stoppedWifi").arg(wifi) : strings.t("tooltip.stopped")
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.popupOpen = !root.popupOpen
        if (root.popupOpen && root.pollingEnabled) root.refreshStatus()
      } else if (mouseButton === Qt.LeftButton) {
        root.toggleMic()
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(270))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight)

    ColumnLayout {
      id: contentColumn
      width: parent.width
      spacing: Style.space(8)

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
          id: statusBadge
          radius: Style.cornerRadius
          color: root.running
            ? Qt.alpha(Commons.Color.urgent, 0.18)
            : Qt.alpha(Commons.Color.popups.text, 0.08)
          implicitWidth: badgeLabel.implicitWidth + Style.space(12)
          implicitHeight: badgeLabel.implicitHeight + Style.space(4)

          Behavior on color {
            ColorAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic }
          }

          Text {
            id: badgeLabel
            anchors.centerIn: parent
            textFormat: Text.PlainText
            text: root.busy
              ? strings.t("status.busy")
              : (root.running ? strings.t("status.active") : strings.t("status.stopped"))
            color: root.running ? Commons.Color.urgent : Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }

      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: {
          if (root.running && root.device) return strings.t("label.device").arg(root.device)
          if (root.savedWifi) return strings.t("label.savedWifi").arg(root.savedWifi)
          return strings.t("label.noDevice")
        }
        color: Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        elide: Text.ElideRight
      }

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(6)

        Button {
          Layout.fillWidth: true
          bordered: true
          active: root.running
          enabled: !root.busy
          text: root.running ? strings.t("action.stop") : strings.t("action.start")
          onClicked: root.toggleMic()
        }

        Button {
          bordered: true
          enabled: !root.busy
          text: strings.t("action.refresh")
          onClicked: root.refreshStatus()
        }
      }

      Button {
        Layout.fillWidth: true
        bordered: true
        enabled: !root.busy
        text: strings.t("action.wifi")
        onClicked: root.runAction("wifi")
      }

      Text {
        Layout.fillWidth: true
        visible: root.feedbackMessage !== ""
        textFormat: Text.PlainText
        text: root.feedbackMessage
        color: root.feedbackIsError ? Commons.Color.urgent : Commons.Color.muted
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }
    }
  }
}
