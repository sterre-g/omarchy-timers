pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Hyprland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model
import "WidgetBridge.js" as WidgetBridge

Panel {
  id: root
  moduleName: "sterre.timers"
  manageIpc: false

  property int cursorIndex: 0
  property bool cursorActive: false
  property string customError: ""

  readonly property int pomodoroMinutes: Math.round(Number(root.setting("pomodoroWorkMinutes", 25)))
  readonly property var customs: root.timerState.customs || []
  readonly property var customRuntimes: root.timerState.customRuntimes || ({})

  property var service: null
  property var serviceListener: null
  readonly property var timerState: root.service ? root.service.snapshot : ({})
  readonly property var rules: root.timerState.rules || []
  readonly property var restorable: root.timerState.restorableRules || []
  readonly property var runtimes: root.timerState.runtimes || ({})
  readonly property double nowMs: root.timerState.nowMs || 0
  readonly property string barText: root.timerState.barText || ""
  readonly property bool onBreak: root.timerState.onBreak === true

  // The bar keeps at most one panel open shell wide, so an IPC open aimed at
  // every monitor would leave the panel on whichever one answered last.
  readonly property string screenName: root.QsWindow.window && root.QsWindow.window.screen
    ? root.QsWindow.window.screen.name
    : ""
  readonly property bool onFocusedScreen: Hyprland.focusedMonitor && root.screenName !== ""
    ? Hyprland.focusedMonitor.name === root.screenName
    : false

  readonly property var widgetActions: ({
    get onFocusedScreen() { return root.onFocusedScreen },
    get opened() { return root.opened },
    open: function () { root.open() },
    close: function () { root.close() },
    toggle: function () { root.toggle() },
    setPomodoroMinutes: function (minutes) { root.setPomodoroMinutes(minutes) }
  })

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  function resolveService() {
    if (!root.bar) return
    const next = WidgetBridge.current()
    if (root.service === next) return
    if (root.service) root.service.unregisterWidget(root.widgetActions)
    root.service = next
    root.attachService()
  }

  // The bar builds a widget first and hands it its settings a moment later.
  // Pushing the empty placeholder in between would rebuild every rule from the
  // defaults and autostart the ones this entry turns off.
  property bool settingsArrived: false

  function attachService() {
    if (!root.service) return
    if (root.settingsArrived) root.service.applySettings(root.settings)
    root.service.registerWidget(root.widgetActions)
  }

  // Preset lengths are written back into the widget's own shell.json entry, so
  // the choice outlives the shell rather than living in this instance.
  function setPomodoroMinutes(minutes) {
    var entry = { id: root.moduleName }
    for (const key in root.settings) {
      if (key !== "id") entry[key] = root.settings[key]
    }
    entry["pomodoroWorkMinutes"] = minutes
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    if (root.service) root.service.applySettings(entry)
  }

  function submitCustom() {
    if (!root.service) return
    var result = root.service.addCustom(customField.text)
    if (result.ok) {
      customField.text = ""
      root.customError = ""
    } else {
      root.customError = result.error
    }
  }

  function ruleAt(index) {
    if (index < 0 || index >= root.rules.length) return null
    return root.rules[index]
  }

  // Removing a rule shortens the list under the cursor, which would otherwise
  // keep pointing past the end and make every key a no-op.
  onRulesChanged: root.cursorIndex = Math.max(0, Math.min(root.rules.length - 1, root.cursorIndex))

  function moveCursor(dx, dy) {
    root.cursorActive = true
    if (dy === 0) return
    root.cursorIndex = Math.max(0, Math.min(root.rules.length - 1, root.cursorIndex + dy))
  }

  onBarChanged: root.resolveService()
  onSettingsChanged: {
    root.settingsArrived = true
    root.attachService()
  }
  Component.onCompleted: {
    root.serviceListener = function () { root.resolveService() }
    WidgetBridge.watch(root.serviceListener)
  }
  Component.onDestruction: {
    WidgetBridge.unwatch(root.serviceListener)
    if (root.service) root.service.unregisterWidget(root.widgetActions)
  }
  onOpenedChanged: if (opened) {
    root.cursorActive = false
    Qt.callLater(function () { keyCatcher.forceActiveFocus() })
  }

  // Not a BarIconButton: since Omarchy 4.5.0 that scales its text to fill an
  // icon box, so a one digit countdown drew large and a three digit one tiny.
  // WidgetButton draws digits as a label and still sizes the icon glyph.
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.barText !== "" ? root.barText : "\uf017"
    fontSize: root.barText !== "" ? Math.round(Style.bar.iconFont * 0.92) : Style.bar.iconFont
    active: root.onBreak
    tooltipText: root.timerState.summaryText || "Timers"
    onPressed: function (buttonCode) {
      if (buttonCode === Qt.RightButton && root.service && root.timerState.due)
        root.service.toggleRule(root.timerState.due.rule.id)
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(520))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: customField.activeFocus
      onMoveRequested: function (dx, dy) {
        if (!root.cursorActive) {
          root.cursorActive = true
          return
        }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: {
        var rule = root.ruleAt(root.cursorIndex)
        if (root.cursorActive && rule && root.service) root.service.toggleRule(rule.id)
      }
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }
      onDeleteRequested: {
        var rule = root.ruleAt(root.cursorIndex)
        if (root.cursorActive && rule && root.service) root.service.removeRule(rule.id)
      }
      onTextKey: function (t) {
        var rule = root.ruleAt(root.cursorIndex)
        if (!rule || !root.service) return
        if (t === "s" || t === "S") root.service.skipRule(rule.id)
        else if (t === "r" || t === "R") root.service.resetRule(rule.id)
        else if (t === "o" || t === "O") root.service.stopRule(rule.id)
      }

      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

      Column {
        id: column
        width: flick.width
        spacing: Style.space(8)

        PanelSectionHeader {
          width: parent.width
          text: "Timers"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        Repeater {
          model: root.rules

          Rectangle {
            id: row

            required property var modelData
            required property int index

            readonly property var runtime: root.runtimes[row.modelData.id]
            readonly property bool hasCursor: root.cursorActive && root.cursorIndex === row.index
            readonly property bool active: row.runtime && row.runtime.phase !== "idle"
            readonly property bool running: row.active && row.runtime.running
            readonly property bool breaking: row.runtime && row.runtime.phase === "break"

            width: parent.width
            implicitHeight: rowContent.implicitHeight + Style.spacing.controlPaddingY * 2
            radius: Style.cornerRadius
            color: row.hasCursor ? Style.hoverFill : "transparent"

            MouseArea {
              anchors.fill: parent
              acceptedButtons: Qt.LeftButton
              onClicked: {
                root.cursorActive = true
                root.cursorIndex = row.index
              }
            }

            Item {
              id: rowContent
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.leftMargin: Style.spacing.controlPaddingX
              anchors.rightMargin: Style.spacing.sm
              implicitHeight: Math.max(labelColumn.implicitHeight, actions.implicitHeight)

              Text {
                id: glyphText
                textFormat: Text.PlainText
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: row.modelData.glyph
                font.family: root.fontFamily
                font.pixelSize: Style.font.iconLarge
                color: row.breaking ? Commons.Color.accent : (row.active ? root.foreground : root.dim)
              }

              Row {
                id: actions
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xs

                PanelActionButton {
                  iconText: row.running ? "\uf04c" : "\uf04b"
                  tooltipText: row.running ? "Pause" : "Start"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: if (root.service) root.service.toggleRule(row.modelData.id)
                }

                PanelActionButton {
                  iconText: "\uf051"
                  tooltipText: "Skip phase"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: if (root.service) root.service.skipRule(row.modelData.id)
                }

                PanelActionButton {
                  iconText: "\uf021"
                  tooltipText: "Restart"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: if (root.service) root.service.resetRule(row.modelData.id)
                }

                PanelActionButton {
                  iconText: "\uf00d"
                  tooltipText: "Remove from this list"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: if (root.service) root.service.removeRule(row.modelData.id)
                }
              }

              Text {
                id: timeText
                textFormat: Text.PlainText
                anchors.right: actions.left
                anchors.rightMargin: Style.spacing.sm
                anchors.verticalCenter: parent.verticalCenter
                text: row.active ? Model.formatClock(Model.remainingSec(row.runtime, root.nowMs)) : "--:--"
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                color: row.running ? root.foreground : root.dim
              }

              Column {
                id: labelColumn
                anchors.left: glyphText.right
                anchors.leftMargin: Style.spacing.controlGap
                anchors.right: timeText.left
                anchors.rightMargin: Style.spacing.sm
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xxs

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: row.modelData.label
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                  color: root.foreground
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  text: Model.phaseText(row.modelData, row.runtime)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: root.dim
                  elide: Text.ElideRight
                }
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          visible: root.rules.length === 0
          text: "No timers. Add one of the defaults back below, or write your own further down."
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.dim
          wrapMode: Text.WordWrap
        }

        Flow {
          width: parent.width
          spacing: Style.spacing.xs
          visible: root.restorable.length > 0

          Repeater {
            model: root.restorable

            Button {
              required property var modelData

              text: modelData.glyph + "  " + modelData.label
              bordered: true
              foreground: root.dim
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: if (root.service) root.service.restoreRule(modelData.id)
            }
          }
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
        }

        PanelSectionHeader {
          width: parent.width
          text: "Focus length"
          foreground: root.dim
          fontFamily: root.fontFamily
        }

        Flow {
          width: parent.width
          spacing: Style.spacing.xs

          Repeater {
            model: Model.POMODORO_PRESETS

            Button {
              required property var modelData

              text: modelData + "m"
              bordered: true
              selected: root.pomodoroMinutes === modelData
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              onClicked: root.setPomodoroMinutes(modelData)
            }
          }
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
        }

        PanelSectionHeader {
          width: parent.width
          text: "Custom timers"
          foreground: root.dim
          fontFamily: root.fontFamily
        }

        Repeater {
          model: root.customs

          Item {
            id: customRow

            required property var modelData
            required property int index

            width: parent.width
            implicitHeight: Math.max(customLabel.implicitHeight, customActions.implicitHeight)

            Column {
              id: customLabel
              anchors.left: parent.left
              anchors.right: customActions.left
              anchors.rightMargin: Style.spacing.sm
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.xxs

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: customRow.modelData.label
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                color: customRow.modelData.enabled === false ? root.dim : root.foreground
                elide: Text.ElideRight
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: Model.describeCustom(customRow.modelData) + ", "
                  + Model.nextDueText(customRow.modelData, root.customRuntimes[customRow.index], Model.clockFrom(new Date()))
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.dim
                elide: Text.ElideRight
              }
            }

            Row {
              id: customActions
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.spacing.xs

              PanelActionButton {
                iconText: customRow.modelData.enabled === false ? "\uf04b" : "\uf04c"
                tooltipText: customRow.modelData.enabled === false ? "Enable" : "Pause"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: if (root.service) root.service.toggleCustom(customRow.index)
              }

              PanelActionButton {
                iconText: "\uf00d"
                tooltipText: "Delete"
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: if (root.service) root.service.removeCustom(customRow.index)
              }
            }
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          visible: root.customs.length === 0
          text: "None yet. Add one below, and it will still be here after a restart."
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.dim
          wrapMode: Text.WordWrap
        }

        Item {
          width: parent.width
          implicitHeight: customField.implicitHeight

          TextField {
            id: customField
            anchors.left: parent.left
            anchors.right: addButton.left
            anchors.rightMargin: Style.spacing.sm
            anchors.verticalCenter: parent.verticalCenter
            placeholderText: "Stretch at 14:30"
            foreground: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            onAccepted: root.submitCustom()
          }

          Button {
            id: addButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: "Add"
            bordered: true
            foreground: root.foreground
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            onClicked: root.submitCustom()
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: root.customError !== "" ? root.customError : "Stretch at 14:30, Standup at 09:45 weekdays, Water every 45"
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.customError !== "" ? Commons.Color.urgent : root.dim
          wrapMode: Text.WordWrap
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: "space start or pause, s skip, r restart, o off, x remove"
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          color: root.dim
          wrapMode: Text.WordWrap
        }
      }
      }
    }
  }
}
