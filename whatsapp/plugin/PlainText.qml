import QtQuick
import qs.Commons
import qs.Commons as Commons

// Plain-text display wrapper so dynamic or untrusted strings never reach
// QML Text.AutoText.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.foreground
  font.family: Style.font.family
  font.pixelSize: Style.font.body
}
