import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Api.js" as Api

// Interactive WhatsApp panel anchored to the bar widget.
// Uses KeyboardPanel so Wayland layer-shell grants full keyboard focus for
// typing replies in the conversation view.
Panel {
  id: root
  moduleName: "gonzidesing.whatsapp"
  ipcTarget: "gonzidesing.whatsapp"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  readonly property string connectionState: hostWidget ? hostWidget.connectionState : "offline"
  readonly property bool daemonReachable: hostWidget ? hostWidget.daemonReachable : false
  readonly property string qrPath: hostWidget ? hostWidget.qrPath : ""
  readonly property double qrUpdatedAt: hostWidget ? hostWidget.qrUpdatedAt : 0
  readonly property int unreadTotal: hostWidget ? hostWidget.unreadTotal : 0
  readonly property string playingAudioPath: hostWidget ? hostWidget.playingAudioPath : _localPlayingAudioPath
  property string _localPlayingAudioPath: ""

  readonly property color contentForeground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dimForeground: Qt.darker(contentForeground, 1.55)
  readonly property color fainterForeground: Qt.darker(contentForeground, 2.05)
  readonly property color urgentColor: bar && bar.urgent ? bar.urgent : Commons.Color.urgent
  readonly property string contentFontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  // Panel view state.
  property string activeView: "chats"
  property string activeChatJid: ""
  property string activeChatName: ""
  property bool activeChatIsGroup: false
  property var chatsModel: []
  property var messagesModel: []
  property bool chatsLoading: false
  property bool messagesLoading: false
  property bool sendingMessage: false
  property bool loggingOut: false
  property bool pickingImage: false
  property bool pastingImage: false
  property string pendingImagePath: ""
  property string inlineError: ""
  property string inlineNotice: ""
  property string copiedImagePath: ""

  property var _chatsReq: null
  property var _messagesReq: null
  property var _sendReq: null
  property var _logoutReq: null
  property var _pickImageReq: null
  property var _clipboardReq: null
  property bool _scrollToBottomPending: false

  readonly property bool isConnected: root.daemonReachable && root.connectionState === "connected"
  readonly property bool isQr: root.daemonReachable && root.connectionState === "qr"
  readonly property bool isConnecting: root.daemonReachable && root.connectionState === "connecting"
  readonly property bool isDisconnected: root.daemonReachable && root.connectionState === "disconnected"
  readonly property bool isOffline: !root.daemonReachable || root.connectionState === "offline"

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function open() {
    inlineError = ""
    if (hostWidget) hostWidget.pollStatus()
    root.controller.show()
    if (root.isConnected) {
      if (root.activeView === "conversation" && root.activeChatJid !== "") {
        fetchMessages(root.activeChatJid, false)
        focusReplyField()
      } else {
        fetchChats(false)
      }
    }
  }

  function close() {
    stopAudioPlayback()
    abortAllRequests()
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  function abortReq(req) {
    if (req) req.abort()
  }

  function abortAllRequests() {
    chatsTimeout.stop()
    messagesTimeout.stop()
    sendTimeout.stop()
    pickImageTimeout.stop()
    clipboardTimeout.stop()
    inlineNoticeTimer.stop()
    copiedFeedbackTimer.stop()
    abortReq(_chatsReq); _chatsReq = null; chatsLoading = false
    abortReq(_messagesReq); _messagesReq = null; messagesLoading = false
    abortReq(_sendReq); _sendReq = null; sendingMessage = false
    abortReq(_logoutReq); _logoutReq = null; loggingOut = false
    abortReq(_pickImageReq); _pickImageReq = null; pickingImage = false
    abortReq(_clipboardReq); _clipboardReq = null; pastingImage = false
  }

  function showInlineNotice(message) {
    inlineNotice = message
    if (message !== "") inlineNoticeTimer.restart()
    else inlineNoticeTimer.stop()
  }

  function clearPendingImage() {
    pendingImagePath = ""
    focusReplyField()
  }

  function retryConnection() {
    inlineError = ""
    if (hostWidget) hostWidget.pollStatus()
  }

  function refreshCurrentView() {
    inlineError = ""
    if (hostWidget) hostWidget.pollStatus()
    if (!root.isConnected) return
    if (root.activeView === "conversation" && root.activeChatJid !== "") {
      fetchMessages(root.activeChatJid, false)
    } else {
      fetchChats(false)
    }
  }

  function fetchChats(silent) {
    if (!root.isConnected) return
    if (_chatsReq) return
    if (!silent) chatsLoading = true
    chatsTimeout.restart()

    _chatsReq = Api.sendJsonRequest(
      "GET",
      "/chats",
      null,
      function(payload) {
        chatsTimeout.stop()
        root._chatsReq = null
        root.chatsLoading = false
        root.chatsModel = Api.parseChats(payload)
        if (!silent) root.inlineError = ""
      },
      function() {
        chatsTimeout.stop()
        root._chatsReq = null
        root.chatsLoading = false
        if (!silent) root.inlineError = strings.t("error.loadChats")
      }
    )
  }

  function fetchMessages(jid, silent) {
    if (!root.isConnected || !jid) return
    if (_messagesReq) return
    if (!silent) messagesLoading = true
    messagesTimeout.restart()

    var requestedJid = jid
    var listView = panel.loadedContent ? panel.loadedContent.messagesList : null
    var wasNearBottom = !listView || listView.atYEnd || (listView.contentHeight - (listView.contentY + listView.height) < Style.space(60))

    _messagesReq = Api.sendJsonRequest(
      "GET",
      "/messages?jid=" + encodeURIComponent(requestedJid),
      null,
      function(payload) {
        messagesTimeout.stop()
        root._messagesReq = null
        root.messagesLoading = false
        if (root.activeChatJid !== requestedJid) return
        var prevLen = root.messagesModel.length
        var parsed = Api.parseMessages(payload)
        root.messagesModel = parsed
        if (!silent) root.inlineError = ""
        if (root._scrollToBottomPending || (wasNearBottom && parsed.length !== prevLen)) {
          root._scrollToBottomPending = false
          scrollMessagesToBottom()
        }
      },
      function() {
        messagesTimeout.stop()
        root._messagesReq = null
        root.messagesLoading = false
        if (!silent && root.activeChatJid === requestedJid)
          root.inlineError = strings.t("error.loadMessages")
      }
    )
  }

  function markChatRead(jid) {
    if (!root.isConnected || !jid) return
    Api.sendJsonRequest(
      "POST",
      "/read",
      { jid: jid },
      function() {
        if (hostWidget) hostWidget.pollStatus()
      },
      function() {}
    )
  }

  function openConversation(chat) {
    if (!chat || !chat.jid) return
    inlineError = ""
    showInlineNotice("")
    pendingImagePath = ""
    abortReq(_messagesReq); _messagesReq = null; messagesLoading = false
    activeChatJid = chat.jid
    activeChatName = chat.name || chat.jid
    activeChatIsGroup = chat.isGroup === true
    messagesModel = []
    _scrollToBottomPending = true
    activeView = "conversation"

    // Optimistically clear unread badge for this chat in local list.
    var updated = []
    for (var i = 0; i < chatsModel.length; i++) {
      var item = chatsModel[i]
      if (item.jid === chat.jid && item.unreadCount > 0) {
        updated.push({
          jid: item.jid,
          name: item.name,
          lastMessage: item.lastMessage,
          timestamp: item.timestamp,
          unreadCount: 0,
          isGroup: item.isGroup
        })
      } else {
        updated.push(item)
      }
    }
    chatsModel = updated

    fetchMessages(chat.jid, false)
    markChatRead(chat.jid)
    focusReplyField()
  }

  function backToChats() {
    inlineError = ""
    showInlineNotice("")
    pendingImagePath = ""
    abortReq(_messagesReq); _messagesReq = null; messagesLoading = false
    activeView = "chats"
    activeChatJid = ""
    activeChatName = ""
    activeChatIsGroup = false
    messagesModel = []
    if (root.isConnected) fetchChats(false)
    focusPanelRoot()
  }

  function pickImageForReply() {
    if (!root.isConnected || root.activeChatJid === "" || root.sendingMessage || root.pickingImage) return
    pickingImage = true
    inlineError = ""
    showInlineNotice("")
    pickImageTimeout.restart()

    var targetJid = root.activeChatJid
    _pickImageReq = Api.pickImage(function(err, data) {
      pickImageTimeout.stop()
      root._pickImageReq = null
      root.pickingImage = false
      if (root.activeChatJid !== targetJid) return
      if (err) {
        root.inlineError = strings.t("error.pickImageFailed")
        return
      }
      if (data && data.ok && data.path) {
        root.pendingImagePath = data.path
        root.focusReplyField()
      }
    })
  }

  function pasteImageFromClipboard(fallbackToTextPaste) {
    if (!root.isConnected || root.activeChatJid === "" || root.sendingMessage || root.pastingImage) return
    pastingImage = true
    inlineError = ""
    clipboardTimeout.restart()

    var targetJid = root.activeChatJid
    _clipboardReq = Api.clipboardImage(function(err, data) {
      clipboardTimeout.stop()
      root._clipboardReq = null
      root.pastingImage = false
      if (root.activeChatJid !== targetJid) return
      if (!err && data && data.ok && data.path) {
        root.pendingImagePath = data.path
        root.showInlineNotice("")
        root.focusReplyField()
        return
      }
      var isNoImage = data && data.error === "no_image"
      if (isNoImage) {
        if (fallbackToTextPaste) {
          var field = panel.loadedContent ? panel.loadedContent.replyField : null
          if (field) {
            if (typeof field.paste === "function") {
              field.paste()
            } else if (field.Window && field.Window.activeFocusItem && typeof field.Window.activeFocusItem.paste === "function") {
              field.Window.activeFocusItem.paste()
            }
          }
        } else {
          root.showInlineNotice(strings.t("image.noClipboard"))
        }
      } else {
        root.inlineError = strings.t("error.clipboardFailed")
      }
    })
  }

  function openMessageImage(imagePath) {
    if (!imagePath) return
    Api.openImage(imagePath, function(err) {
      if (err) {
        root.inlineError = strings.t("error.openImageFailed")
      }
    })
  }

  function setPlayingAudioPath(path) {
    var clean = path || ""
    if (hostWidget && "playingAudioPath" in hostWidget) {
      hostWidget.playingAudioPath = clean
    } else {
      _localPlayingAudioPath = clean
    }
  }

  function toggleAudioPlayback(audioPath) {
    if (!root.isConnected || !audioPath) return
    inlineError = ""
    Api.playAudio(audioPath, function(err, data) {
      if (err || !data || data.ok === false) {
        root.inlineError = strings.t("errors.audioPlayFailed")
        return
      }
      root.setPlayingAudioPath(data.playing ? (data.path || audioPath) : "")
    })
  }

  function stopAudioPlayback() {
    if (root.playingAudioPath === "") return
    root.setPlayingAudioPath("")
    Api.stopAudio(function() {})
  }

  function copyMessageImage(imagePath) {
    if (!imagePath) return
    Api.copyImage(imagePath, function(err, data) {
      if (err || (data && data.ok === false)) {
        root.inlineError = strings.t("error.copyImageFailed")
      } else {
        root.copiedImagePath = imagePath
        copiedFeedbackTimer.restart()
      }
    })
  }

  function sendReply() {
    if (!root.isConnected || root.activeChatJid === "" || root.sendingMessage) return
    var field = panel.loadedContent ? panel.loadedContent.replyField : null
    var text = field ? String(field.text || "").trim() : ""
    var imagePath = root.pendingImagePath
    if (text === "" && imagePath === "") return

    sendingMessage = true
    inlineError = ""
    showInlineNotice("")
    sendTimeout.restart()

    var targetJid = root.activeChatJid
    if (imagePath !== "") {
      _sendReq = Api.sendImage(targetJid, imagePath, text, function(err, data) {
        sendTimeout.stop()
        root._sendReq = null
        root.sendingMessage = false
        if (err || (data && data.ok === false)) {
          root.inlineError = strings.t("error.sendImageFailed")
          return
        }
        root.pendingImagePath = ""
        if (field) field.text = ""
        root._scrollToBottomPending = true
        if (root.activeChatJid === targetJid) {
          root.fetchMessages(targetJid, false)
        }
        if (hostWidget) hostWidget.pollStatus()
      })
    } else {
      _sendReq = Api.sendJsonRequest(
        "POST",
        "/send",
        { jid: targetJid, text: text },
        function() {
          sendTimeout.stop()
          root._sendReq = null
          root.sendingMessage = false
          if (field) field.text = ""
          root._scrollToBottomPending = true
          if (root.activeChatJid === targetJid) {
            root.fetchMessages(targetJid, false)
          }
          if (hostWidget) hostWidget.pollStatus()
        },
        function() {
          sendTimeout.stop()
          root._sendReq = null
          root.sendingMessage = false
          root.inlineError = strings.t("error.sendFailed")
        }
      )
    }
  }

  function logoutSession() {
    if (!root.isConnected || root.loggingOut) return
    stopAudioPlayback()
    loggingOut = true
    inlineError = ""
    _logoutReq = Api.sendJsonRequest(
      "POST",
      "/logout",
      {},
      function() {
        root._logoutReq = null
        root.loggingOut = false
        root.chatsModel = []
        root.messagesModel = []
        root.pendingImagePath = ""
        root.showInlineNotice("")
        root.activeView = "chats"
        root.activeChatJid = ""
        root.activeChatName = ""
        if (hostWidget) hostWidget.pollStatus()
      },
      function() {
        root._logoutReq = null
        root.loggingOut = false
        root.inlineError = strings.t("error.logoutFailed")
      }
    )
  }

  function scrollMessagesToBottom() {
    Qt.callLater(function() {
      var listView = panel.loadedContent ? panel.loadedContent.messagesList : null
      if (listView && listView.count > 0) {
        listView.positionViewAtEnd()
      }
    })
  }

  function focusReplyField() {
    Qt.callLater(function() {
      var field = panel.loadedContent ? panel.loadedContent.replyField : null
      if (field && root.opened && root.activeView === "conversation") {
        field.forceActiveFocus()
      }
    })
  }

  function focusPanelRoot() {
    Qt.callLater(function() {
      if (panel.loadedContent && root.opened) {
        panel.loadedContent.forceActiveFocus()
      }
    })
  }

  onIsConnectedChanged: {
    if (root.isConnected && root.opened) {
      if (root.activeView === "conversation" && root.activeChatJid !== "") {
        fetchMessages(root.activeChatJid, false)
      } else {
        fetchChats(false)
      }
    } else if (!root.isConnected) {
      setPlayingAudioPath("")
      activeView = "chats"
      activeChatJid = ""
      activeChatName = ""
      pendingImagePath = ""
      showInlineNotice("")
      messagesModel = []
    }
  }

  onOpenedChanged: {
    if (!opened) {
      stopAudioPlayback()
      abortAllRequests()
    }
  }

  Component.onDestruction: {
    stopAudioPlayback()
    abortAllRequests()
  }

  // Fast polling only while panel is open and connected.
  Timer {
    id: fastPollTimer
    interval: 3000
    repeat: true
    running: root.opened && root.isConnected
    onTriggered: {
      if (root.playingAudioPath !== "" && hostWidget) {
        hostWidget.pollStatus()
      }
      if (root.activeView === "conversation" && root.activeChatJid !== "") {
        root.fetchMessages(root.activeChatJid, true)
      } else {
        root.fetchChats(true)
      }
    }
  }

  Timer {
    id: chatsTimeout
    interval: 3000
    repeat: false
    onTriggered: {
      root.abortReq(root._chatsReq)
      root._chatsReq = null
      root.chatsLoading = false
    }
  }

  Timer {
    id: messagesTimeout
    interval: 3000
    repeat: false
    onTriggered: {
      root.abortReq(root._messagesReq)
      root._messagesReq = null
      root.messagesLoading = false
    }
  }

  Timer {
    id: sendTimeout
    interval: 15000
    repeat: false
    onTriggered: {
      root.abortReq(root._sendReq)
      root._sendReq = null
      root.sendingMessage = false
      root.inlineError = root.pendingImagePath !== ""
        ? strings.t("error.sendImageFailed")
        : strings.t("error.sendFailed")
    }
  }

  Timer {
    id: pickImageTimeout
    interval: 125000
    repeat: false
    onTriggered: {
      root.abortReq(root._pickImageReq)
      root._pickImageReq = null
      root.pickingImage = false
    }
  }

  Timer {
    id: clipboardTimeout
    interval: 5000
    repeat: false
    onTriggered: {
      root.abortReq(root._clipboardReq)
      root._clipboardReq = null
      root.pastingImage = false
      root.inlineError = strings.t("error.clipboardFailed")
    }
  }

  Timer {
    id: inlineNoticeTimer
    interval: 2600
    repeat: false
    onTriggered: root.inlineNotice = ""
  }

  Timer {
    id: copiedFeedbackTimer
    interval: 1800
    repeat: false
    onTriggered: root.copiedImagePath = ""
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(390))
    contentHeight: panel.fittedContentHeight(Style.space(480))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias replyField: replyField
      property alias messagesList: messagesList

      anchors.fill: parent
      implicitHeight: Style.space(480)
      blocked: replyField.activeFocus

      onCloseRequested: {
        if (root.isConnected && root.activeView === "conversation") {
          root.backToChats()
        } else {
          root.close()
        }
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }

      // ---- 1. Offline / Disconnected / Connecting states
      Item {
        anchors.fill: parent
        visible: root.isOffline || root.isDisconnected || root.isConnecting

        Column {
          anchors.centerIn: parent
          width: parent.width - Style.space(32)
          spacing: Style.space(10)

          PlainText {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "\u{F05A3}"
            color: root.isConnecting ? Commons.Color.accent : root.dimForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.space(36)
          }

          PlainText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: root.isConnecting
              ? strings.t("status.connectingTitle")
              : (root.isDisconnected
                ? strings.t("status.disconnectedTitle")
                : strings.t("status.offlineTitle"))
            color: root.contentForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          PlainText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: root.isConnecting
              ? strings.t("status.connectingSubtitle")
              : (root.isDisconnected
                ? strings.t("status.disconnectedSubtitle")
                : strings.t("status.offlineSubtitle"))
            color: root.dimForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Item {
            width: parent.width
            height: Style.space(4)
          }

          Button {
            anchors.horizontalCenter: parent.horizontalCenter
            bordered: true
            text: strings.t("action.retry")
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            onClicked: root.retryConnection()
          }
        }
      }

      // ---- 2. QR Linking state
      Item {
        anchors.fill: parent
        visible: root.isQr

        Column {
          anchors.centerIn: parent
          width: parent.width - Style.space(24)
          spacing: Style.space(12)

          PlainText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            text: strings.t("qr.title")
            color: root.contentForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          // White rounded padding frame preserves QR contrast on dark themes.
          Rectangle {
            id: qrFrame
            anchors.horizontalCenter: parent.horizontalCenter
            width: Style.space(236)
            height: Style.space(236)
            radius: Style.cornerRadius > 0 ? Style.cornerRadius : Style.space(8)
            color: "#FFFFFF"

            Image {
              id: qrImage
              anchors.fill: parent
              anchors.margins: Style.space(12)
              source: Api.buildQrUrl(root.qrPath, root.qrUpdatedAt)
              cache: false
              asynchronous: true
              fillMode: Image.PreserveAspectFit
              smooth: false
            }

            PlainText {
              anchors.centerIn: parent
              visible: qrImage.status !== Image.Ready
              text: strings.t("qr.loading")
              color: "#222222"
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }

          PlainText {
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            text: strings.t("qr.instructions")
            color: root.dimForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
          }

          Button {
            anchors.horizontalCenter: parent.horizontalCenter
            bordered: true
            text: strings.t("action.refresh")
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            onClicked: root.retryConnection()
          }
        }
      }

      // ---- 3. Connected — Chats List view
      Item {
        anchors.fill: parent
        visible: root.isConnected && root.activeView === "chats"

        // Header
        Item {
          id: chatsHeader
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.space(34)

          Row {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(8)

            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{F05A3}"
              color: Commons.Color.accent
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.heading
            }

            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("title")
              color: root.contentForeground
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
          }

          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            PanelActionButton {
              iconText: "\u{F0450}"
              tooltipText: Api.neutralizeMarkup(strings.t("action.refresh"))
              foreground: root.contentForeground
              fontFamily: root.contentFontFamily
              enabled: !root.chatsLoading
              onClicked: root.refreshCurrentView()
            }

            PanelActionButton {
              iconText: "\u{F0343}"
              tooltipText: Api.neutralizeMarkup(strings.t("action.logout"))
              foreground: root.dimForeground
              hoverColor: root.urgentColor
              fontFamily: root.contentFontFamily
              enabled: !root.loggingOut
              onClicked: root.logoutSession()
            }
          }
        }

        // Divider
        Rectangle {
          id: chatsDivider
          anchors.top: chatsHeader.bottom
          anchors.topMargin: Style.space(6)
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.spacing.hairline
          color: root.contentForeground
          opacity: 0.14
        }

        // Inline error banner
        Rectangle {
          id: chatsErrorBanner
          visible: root.inlineError !== ""
          anchors.top: chatsDivider.bottom
          anchors.topMargin: visible ? Style.space(6) : 0
          anchors.left: parent.left
          anchors.right: parent.right
          height: visible ? (chatsErrorText.implicitHeight + Style.space(10)) : 0
          radius: Style.cornerRadius
          color: Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.16)

          PlainText {
            id: chatsErrorText
            anchors.fill: parent
            anchors.margins: Style.space(5)
            text: root.inlineError
            color: root.urgentColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }

        // Chats list
        ListView {
          id: chatsList
          anchors.top: chatsErrorBanner.bottom
          anchors.topMargin: Style.space(6)
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          clip: true
          spacing: Style.space(2)
          boundsBehavior: Flickable.StopAtBounds
          model: root.chatsModel

          delegate: Rectangle {
            required property var modelData
            width: chatsList.width
            height: Style.space(54)
            radius: Style.cornerRadius
            color: chatMouse.containsMouse
              ? Style.hoverFillFor(root.contentForeground, Commons.Color.accent)
              : "transparent"

            Behavior on color {
              ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
            }

            Column {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.space(10)
              anchors.rightMargin: Style.space(10)
              spacing: Style.space(3)

              // Top line: Contact/Group name + Timestamp
              Item {
                width: parent.width
                height: nameLabel.implicitHeight

                PlainText {
                  id: nameLabel
                  anchors.left: parent.left
                  anchors.right: timeLabel.left
                  anchors.rightMargin: Style.space(8)
                  text: modelData.name
                  color: root.contentForeground
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.body
                  font.bold: modelData.unreadCount > 0
                  elide: Text.ElideRight
                }

                PlainText {
                  id: timeLabel
                  anchors.right: parent.right
                  anchors.verticalCenter: nameLabel.verticalCenter
                  text: Api.formatChatTime(modelData.timestamp, root.formatLocale, strings.t("time.yesterday"))
                  color: modelData.unreadCount > 0 ? Commons.Color.accent : root.dimForeground
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              // Bottom line: Last message preview + Unread badge
              Item {
                width: parent.width
                height: Math.max(previewLabel.implicitHeight, unreadPill.visible ? unreadPill.height : 0)

                PlainText {
                  id: previewLabel
                  anchors.left: parent.left
                  anchors.right: unreadPill.visible ? unreadPill.left : parent.right
                  anchors.rightMargin: unreadPill.visible ? Style.space(8) : 0
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.lastMessage !== "" ? modelData.lastMessage : strings.t("chats.noMessages")
                  color: root.dimForeground
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.bodySmall
                  elide: Text.ElideRight
                }

                Rectangle {
                  id: unreadPill
                  visible: modelData.unreadCount > 0
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  height: Style.space(18)
                  width: Math.max(height, unreadCountText.implicitWidth + Style.space(10))
                  radius: height / 2
                  color: Commons.Color.accent

                  PlainText {
                    id: unreadCountText
                    anchors.centerIn: parent
                    text: Commons.I18n.formatNumber(modelData.unreadCount)
                    color: Commons.Color.background
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                }
              }
            }

            MouseArea {
              id: chatMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.openConversation(modelData)
            }
          }
        }

        // Empty / Loading state for chats
        PlainText {
          anchors.centerIn: chatsList
          visible: root.chatsModel.length === 0
          text: root.chatsLoading ? strings.t("chats.loading") : strings.t("chats.empty")
          color: root.dimForeground
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      // ---- 4. Connected — Conversation view
      Item {
        anchors.fill: parent
        visible: root.isConnected && root.activeView === "conversation"

        // Header
        Item {
          id: convHeader
          anchors.top: parent.top
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.space(34)

          PanelActionButton {
            id: backButton
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            iconText: Commons.I18n.rightToLeft ? "→" : "←"
            tooltipText: Api.neutralizeMarkup(strings.t("action.back"))
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            onClicked: root.backToChats()
          }

          PlainText {
            anchors.left: backButton.right
            anchors.leftMargin: Style.space(8)
            anchors.right: convRefreshButton.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: root.activeChatName
            color: root.contentForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
          }

          PanelActionButton {
            id: convRefreshButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{F0450}"
            tooltipText: Api.neutralizeMarkup(strings.t("action.refresh"))
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            enabled: !root.messagesLoading
            onClicked: root.refreshCurrentView()
          }
        }

        // Divider
        Rectangle {
          id: convDivider
          anchors.top: convHeader.bottom
          anchors.topMargin: Style.space(6)
          anchors.left: parent.left
          anchors.right: parent.right
          height: Style.spacing.hairline
          color: root.contentForeground
          opacity: 0.14
        }

        // Messages ListView
        ListView {
          id: messagesList
          anchors.top: convDivider.bottom
          anchors.topMargin: Style.space(8)
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: convErrorBanner.top
          anchors.bottomMargin: Style.space(8)
          clip: true
          spacing: Style.space(6)
          boundsBehavior: Flickable.StopAtBounds
          model: root.messagesModel

          delegate: Item {
            required property var modelData
            width: messagesList.width
            height: bubble.height

            readonly property real maxBubbleWidth: Math.round(messagesList.width * 0.78)
            readonly property bool showSender: root.activeChatIsGroup && !modelData.fromMe && modelData.sender !== ""
            readonly property bool hasImage: modelData.imagePath !== undefined && modelData.imagePath !== ""
            readonly property bool hasAudio: modelData.audioPath !== undefined && modelData.audioPath !== ""
            readonly property bool isPlayingAudio: hasAudio && root.playingAudioPath === modelData.audioPath
            readonly property bool showCaption: modelData.text !== ""
              && (!hasImage || modelData.text.trim() !== "[Image]")
              && (!hasAudio || modelData.text.trim() !== "[Audio]")
            readonly property real maxImgWidth: Math.min(Style.space(210), maxBubbleWidth - Style.space(20))
            readonly property real maxImgHeight: Style.space(170)

            Rectangle {
              id: bubble
              anchors.right: modelData.fromMe ? parent.right : undefined
              anchors.left: modelData.fromMe ? undefined : parent.left
              width: Math.min(maxBubbleWidth, Math.max(Style.space(64), bubbleContent.implicitWidth + Style.space(20)))
              height: bubbleContent.implicitHeight + Style.space(14)
              radius: Style.cornerRadius > 0 ? Style.cornerRadius : Style.space(6)
              color: modelData.fromMe
                ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.22)
                : Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.08)

              ColumnLayout {
                id: bubbleContent
                anchors.fill: parent
                anchors.topMargin: Style.space(7)
                anchors.bottomMargin: Style.space(7)
                anchors.leftMargin: Style.space(10)
                anchors.rightMargin: Style.space(10)
                spacing: Style.space(4)

                PlainText {
                  visible: showSender
                  Layout.fillWidth: true
                  Layout.maximumWidth: maxBubbleWidth - Style.space(20)
                  text: modelData.sender
                  color: Commons.Color.accent
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                  elide: Text.ElideRight
                }

                Rectangle {
                  id: imageContainer
                  visible: hasImage
                  readonly property real imgScale: (msgImage.implicitWidth > 0 && msgImage.implicitHeight > 0)
                    ? Math.min(1, maxImgWidth / msgImage.implicitWidth, maxImgHeight / msgImage.implicitHeight)
                    : 1
                  Layout.preferredWidth: (msgImage.status === Image.Ready && msgImage.implicitWidth > 0)
                    ? Math.max(Style.space(64), Math.round(msgImage.implicitWidth * imgScale))
                    : maxImgWidth
                  Layout.preferredHeight: (msgImage.status === Image.Ready && msgImage.implicitHeight > 0)
                    ? Math.max(Style.space(48), Math.round(msgImage.implicitHeight * imgScale))
                    : Style.space(110)
                  Layout.maximumWidth: maxImgWidth
                  Layout.maximumHeight: maxImgHeight
                  radius: Style.cornerRadius > 0 ? Math.max(Style.space(4), Style.cornerRadius - Style.space(2)) : Style.space(6)
                  color: Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.06)
                  clip: true

                  Image {
                    id: msgImage
                    anchors.fill: parent
                    source: hasImage ? ("file://" + modelData.imagePath) : ""
                    asynchronous: true
                    fillMode: Image.PreserveAspectFit
                    sourceSize.width: Math.round(maxImgWidth * 2)
                    sourceSize.height: Math.round(maxImgHeight * 2)
                  }

                  PlainText {
                    anchors.centerIn: parent
                    visible: hasImage && msgImage.status === Image.Loading
                    text: strings.t("image.loading")
                    color: root.dimForeground
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                  }

                  Rectangle {
                    anchors.fill: parent
                    color: Commons.Color.background
                    opacity: imgMouse.containsMouse ? 0.14 : 0
                    Behavior on opacity {
                      NumberAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
                    }
                  }

                  MouseArea {
                    id: imgMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.openMessageImage(modelData.imagePath)
                  }
                }

                Rectangle {
                  id: audioContainer
                  visible: hasAudio
                  Layout.fillWidth: true
                  Layout.minimumWidth: Style.space(170)
                  Layout.maximumWidth: maxBubbleWidth - Style.space(20)
                  implicitWidth: audioRow.implicitWidth + Style.space(16)
                  implicitHeight: Math.max(Style.space(36), audioPlayButton.implicitHeight + Style.space(6))
                  radius: Style.cornerRadius > 0 ? Math.max(Style.space(4), Style.cornerRadius - Style.space(2)) : Style.space(6)
                  color: isPlayingAudio
                    ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.16)
                    : Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.08)

                  Behavior on color {
                    ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
                  }

                  RowLayout {
                    id: audioRow
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(6)
                    anchors.rightMargin: Style.space(10)
                    spacing: Style.space(8)

                    PanelActionButton {
                      id: audioPlayButton
                      Layout.alignment: Qt.AlignVCenter
                      iconText: isPlayingAudio ? "\u{F04DB}" : "\u{F040A}"
                      tooltipText: Api.neutralizeMarkup(isPlayingAudio ? strings.t("conversation.stopAudio") : strings.t("conversation.playAudio"))
                      foreground: isPlayingAudio ? Commons.Color.accent : root.contentForeground
                      fontFamily: root.contentFontFamily
                      onClicked: root.toggleAudioPlayback(modelData.audioPath)
                    }

                    PlainText {
                      Layout.fillWidth: true
                      Layout.alignment: Qt.AlignVCenter
                      text: strings.t("conversation.voiceMessage")
                      color: isPlayingAudio ? Commons.Color.accent : root.contentForeground
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: isPlayingAudio
                      elide: Text.ElideRight
                    }

                    PlainText {
                      visible: modelData.audioDuration > 0
                      Layout.alignment: Qt.AlignVCenter
                      text: Api.formatDuration(modelData.audioDuration)
                      color: isPlayingAudio ? Commons.Color.accent : root.dimForeground
                      font.family: root.contentFontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                PlainText {
                  visible: showCaption
                  Layout.fillWidth: true
                  Layout.maximumWidth: maxBubbleWidth - Style.space(20)
                  text: modelData.text
                  color: root.contentForeground
                  font.family: root.contentFontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.Wrap
                }

                RowLayout {
                  Layout.fillWidth: true
                  spacing: Style.space(6)

                  Rectangle {
                    id: copyImageBtn
                    visible: hasImage
                    readonly property bool isCopied: root.copiedImagePath === modelData.imagePath
                    implicitWidth: copyBtnRow.implicitWidth + Style.space(10)
                    implicitHeight: copyBtnRow.implicitHeight + Style.space(4)
                    radius: Style.cornerRadius > 0 ? Math.min(Style.cornerRadius, Style.space(4)) : Style.space(4)
                    color: copyMouse.containsMouse
                      ? Style.hoverFillFor(root.contentForeground, Commons.Color.accent)
                      : Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.08)

                    Behavior on color {
                      ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic }
                    }

                    Row {
                      id: copyBtnRow
                      anchors.centerIn: parent
                      spacing: Style.space(4)

                      PlainText {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "\u{F018F}"
                        color: copyImageBtn.isCopied ? Commons.Color.accent : root.dimForeground
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                      }

                      PlainText {
                        anchors.verticalCenter: parent.verticalCenter
                        text: copyImageBtn.isCopied ? strings.t("image.copied") : strings.t("image.copy")
                        color: copyImageBtn.isCopied ? Commons.Color.accent : root.dimForeground
                        font.family: root.contentFontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    MouseArea {
                      id: copyMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: root.copyMessageImage(modelData.imagePath)
                    }
                  }

                  Item { Layout.fillWidth: true }

                  PlainText {
                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                    text: Api.formatMessageTime(modelData.timestamp, root.formatLocale)
                    color: root.dimForeground
                    font.family: root.contentFontFamily
                    font.pixelSize: Style.font.caption
                  }
                }
              }
            }
          }
        }

        // Empty / Loading state for messages
        PlainText {
          anchors.centerIn: messagesList
          visible: root.messagesModel.length === 0
          text: root.messagesLoading ? strings.t("conversation.loading") : strings.t("conversation.empty")
          color: root.dimForeground
          font.family: root.contentFontFamily
          font.pixelSize: Style.font.bodySmall
        }

        // Inline error banner above notice / staged image / reply bar
        Rectangle {
          id: convErrorBanner
          visible: root.inlineError !== ""
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: convNoticeBanner.top
          anchors.bottomMargin: visible ? Style.space(6) : 0
          height: visible ? (convErrorText.implicitHeight + Style.space(10)) : 0
          radius: Style.cornerRadius
          color: Qt.rgba(root.urgentColor.r, root.urgentColor.g, root.urgentColor.b, 0.16)

          PlainText {
            id: convErrorText
            anchors.fill: parent
            anchors.margins: Style.space(5)
            text: root.inlineError
            color: root.urgentColor
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }

        // Brief inline notice banner (e.g., clipboard has no image)
        Rectangle {
          id: convNoticeBanner
          visible: root.inlineNotice !== "" && root.inlineError === ""
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: pendingImageBar.top
          anchors.bottomMargin: visible ? Style.space(6) : 0
          height: visible ? (convNoticeText.implicitHeight + Style.space(10)) : 0
          radius: Style.cornerRadius
          color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.14)

          PlainText {
            id: convNoticeText
            anchors.fill: parent
            anchors.margins: Style.space(5)
            text: root.inlineNotice
            color: root.contentForeground
            font.family: root.contentFontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }

        // Staged image preview strip above reply input
        Rectangle {
          id: pendingImageBar
          visible: root.pendingImagePath !== ""
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: replyBar.top
          anchors.bottomMargin: visible ? Style.space(6) : 0
          height: visible ? Style.space(54) : 0
          radius: Style.cornerRadius > 0 ? Style.cornerRadius : Style.space(6)
          color: Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.08)
          border.width: Style.spacing.hairline
          border.color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.35)

          Rectangle {
            id: pendingThumbFrame
            anchors.left: parent.left
            anchors.leftMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(44)
            height: Style.space(44)
            radius: Style.cornerRadius > 0 ? Math.max(Style.space(3), Style.cornerRadius - Style.space(2)) : Style.space(4)
            color: Qt.rgba(root.contentForeground.r, root.contentForeground.g, root.contentForeground.b, 0.08)
            clip: true

            Image {
              anchors.fill: parent
              source: root.pendingImagePath !== "" ? ("file://" + root.pendingImagePath) : ""
              asynchronous: true
              fillMode: Image.PreserveAspectCrop
              sourceSize.width: 88
              sourceSize.height: 88
            }
          }

          Column {
            anchors.left: pendingThumbFrame.right
            anchors.leftMargin: Style.space(8)
            anchors.right: clearPendingButton.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            PlainText {
              width: parent.width
              text: Api.fileNameFromPath(root.pendingImagePath)
              color: root.contentForeground
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.bodySmall
              font.bold: true
              elide: Text.ElideMiddle
            }

            PlainText {
              width: parent.width
              text: strings.t("image.readyToSend")
              color: root.dimForeground
              font.family: root.contentFontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          PanelActionButton {
            id: clearPendingButton
            anchors.right: parent.right
            anchors.rightMargin: Style.space(4)
            anchors.verticalCenter: parent.verticalCenter
            iconText: "×"
            tooltipText: Api.neutralizeMarkup(strings.t("action.removeImage"))
            foreground: root.dimForeground
            hoverColor: root.urgentColor
            fontFamily: root.contentFontFamily
            enabled: !root.sendingMessage
            onClicked: root.clearPendingImage()
          }
        }

        // Bottom reply bar
        Item {
          id: replyBar
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.bottom: parent.bottom
          height: Math.max(replyField.implicitHeight, sendButton.implicitHeight, attachImageButton.implicitHeight)

          PanelActionButton {
            id: attachImageButton
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{F02E9}"
            tooltipText: Api.neutralizeMarkup(strings.t("action.attachImage"))
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            enabled: !root.sendingMessage && !root.pickingImage
            onClicked: root.pickImageForReply()
          }

          PanelActionButton {
            id: pasteImageButton
            anchors.left: attachImageButton.right
            anchors.leftMargin: Style.space(2)
            anchors.verticalCenter: parent.verticalCenter
            iconText: "\u{F0192}"
            tooltipText: Api.neutralizeMarkup(strings.t("action.pasteImage"))
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            enabled: !root.sendingMessage && !root.pastingImage
            onClicked: root.pasteImageFromClipboard(false)
          }

          TextField {
            id: replyField
            anchors.left: pasteImageButton.right
            anchors.leftMargin: Style.space(4)
            anchors.right: sendButton.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            placeholderText: root.pendingImagePath !== ""
              ? strings.t("conversation.captionPlaceholder")
              : strings.t("conversation.placeholder")
            foreground: root.contentForeground
            font.family: root.contentFontFamily
            enabled: !root.sendingMessage

            Keys.onShortcutOverride: function(event) {
              if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V) {
                event.accepted = true
              }
            }
            Keys.onPressed: function(event) {
              if ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V) {
                event.accepted = true
                root.pasteImageFromClipboard(true)
              }
            }
            Keys.onReturnPressed: root.sendReply()
            Keys.onEnterPressed: root.sendReply()
            Keys.onEscapePressed: root.backToChats()
          }

          Button {
            id: sendButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            height: replyField.implicitHeight
            bordered: true
            text: strings.t("action.send")
            foreground: root.contentForeground
            fontFamily: root.contentFontFamily
            enabled: !root.sendingMessage && (String(replyField.text || "").trim() !== "" || root.pendingImagePath !== "")
            onClicked: root.sendReply()
          }
        }
      }
    }
  }
}
