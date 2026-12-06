import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons
import qs.Ui
import "Firmware.js" as Firmware

// Secure Boot, live in the bar. When a firmware visit drops the platform key,
// the firmware sits in Setup Mode and verifies nothing; the card offers the
// same re-enrollment Omarchy's own tooling performs, then says to reboot.
BarWidget {
  id: root
  moduleName: "io.github.mollymillions2035.secure-boot-monitor"

  // Set by `omarchy agent look plugin --set previewState=lapsed` to render a
  // state this machine is not in. It changes what is drawn, never what a
  // click does: repairKeys() checks the firmware itself.
  property string previewState: ""

  property bool popupOpen: false
  property bool repairing: false
  // "", "done", "dismissed", "denied" or "failed".
  property string outcome: ""
  property string failure: ""
  // Armed once at startup when Secure Boot is not enforcing, so the alert is
  // sent after the notification daemon has finished coming up with the shell.
  property bool notifyArmed: false
  // Set the moment a repair succeeds, and by the marker it leaves behind, so
  // the pending state survives a shell restart without a reboot.
  property bool repairPending: false

  readonly property string stateDir: {
    var xdg = Quickshell.env("XDG_STATE_HOME")
    var home = Quickshell.env("HOME") || ""
    return (xdg !== "" ? xdg : home + "/.local/state") + "/omarchy"
  }

  Status { id: firmware }
  readonly property bool previewing: previewState !== ""

  // The repair leaves a marker for this boot, so a shell restart before the
  // reboot still shows that Secure Boot is waiting for one.
  property Commons.WatchedFile bootIdFile: Commons.WatchedFile {
    path: "/proc/sys/kernel/random/boot_id"
  }
  property Commons.WatchedFile pendingFile: Commons.WatchedFile {
    path: root.stateDir + "/secure-boot-repair-pending"
  }
  readonly property string bootId: String(bootIdFile.text || "").trim()
  readonly property bool markerPending: bootId !== ""
    && String(pendingFile.text || "").trim() === bootId
  readonly property bool rebootPending: repairPending || markerPending

  readonly property string secureState: previewing ? previewState : (rebootPending ? "pending" : firmware.state)
  // The firmware state under a pending reboot, for the details the card shows.
  readonly property string detailState: previewing
    ? (previewState === "pending" ? "on" : previewState)
    : firmware.state

  readonly property var shownValues: previewing ? previewValues(previewState) : firmware.values
  readonly property string shownModeKey: Firmware.modeKey(shownValues)
  readonly property bool shownHasPlatformKey: previewing ? previewState !== "lapsed" : firmware.hasPlatformKey

  readonly property color stateColor: {
    switch (secureState) {
    case "on": return Commons.Color.accent
    case "audit":
    case "pending": return Commons.Color.warning
    case "lapsed":
    case "off": return Commons.Color.urgent
    default: return Commons.Color.muted
    }
  }

  visible: true
  // The icon button already flips its slot for a vertical bar. Follow the
  // bar's thickness on every edge so the widget keeps the same bounds the
  // button reports, whether the bar is horizontal or on the left or right.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function close() { root.popupOpen = false }

  function iconFor(state) {
    switch (secureState) {
    case "on": return "󰌾"
    case "audit": return "󰣮"
    case "pending": return "󰥿"
    case "lapsed": return "󰌿"
    case "off": return "󱙱"
    default: return "󰣯"
    }
  }

  // The variables the given state would have, so a preview's details agree
  // with the title above them.
  function previewValues(state) {
    switch (secureState) {
    case "on": return ({ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0, deployedMode: 1 })
    case "audit": return ({ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 1, deployedMode: 0 })
    case "lapsed": return ({ uefi: true, secureBoot: 0, setupMode: 1, auditMode: 0, deployedMode: 0 })
    case "off": return ({ uefi: true, secureBoot: 0, setupMode: 0, auditMode: 0, deployedMode: 0 })
    case "pending": return ({ uefi: true, secureBoot: 1, setupMode: 0, auditMode: 0, deployedMode: 1 })
    case "unsupported": return ({ uefi: false, secureBoot: -1, setupMode: -1, auditMode: -1, deployedMode: -1 })
    default: return ({ uefi: true, secureBoot: -1, setupMode: -1, auditMode: -1, deployedMode: -1 })
    }
  }

  function bodyText() {
    if (repairing) return strings.t("repair.busy")
    if (secureState === "pending") return strings.t("body.pending")
    if (outcome === "done") return strings.t("repair.done")
    if (secureState === "off") return shownHasPlatformKey ? strings.t("body.off") : strings.t("body.off.noKeys")
    return strings.t("body." + secureState)
  }

  readonly property var detailRows: {
    var rows = []
    if (!Firmware.known(detailState)) return rows
    rows.push({ label: strings.t("detail.mode"), value: strings.t("mode." + shownModeKey) })
    rows.push({
      label: strings.t("detail.platformKey"),
      value: shownHasPlatformKey ? strings.t("key.present") : strings.t("key.absent")
    })
    if (firmware.firmwareLabel !== "")
      rows.push({ label: strings.t("detail.firmware"), value: firmware.firmwareLabel })
    return rows
  }

  // The keys were dropped and the firmware is waiting for new ones. Only then
  // does the card offer to write them; in every other mode the firmware
  // refuses, so pointing at its settings is the honest action.
  readonly property bool canRepair: secureState === "lapsed"
  readonly property bool showRepair: canRepair && !repairing && outcome !== "done"
  readonly property bool showSetup: secureState === "off" || secureState === "unknown" || (canRepair && outcome === "failed")
  readonly property bool showReboot: secureState === "pending"

  function repairKeys() {
    if (repairing) return
    // The preview state is for looking, not for acting.
    if (firmware.state !== "lapsed" || rebootPending) return
    outcome = ""
    failure = ""
    repairing = true
    // The shell's polkit agent names the prompt after what it is for; pkexec
    // then runs the same re-enrollment the Omarchy tooling does. A dismissed
    // or refused prompt exits 126 or 127 and changes nothing.
    repair.command = [
      "bash", "-c",
      'omarchy-shell -q omarchy.polkit expect "omarchy-boot-secure enable --yes" "$1"\n' +
      'exec pkexec omarchy-boot-secure enable --yes',
      "secure-boot-repair", strings.t("repair.reason")
    ]
    repair.running = true
  }

  // The same command the Omarchy menu's System > Reboot item runs.
  function rebootNow() {
    popupOpen = false
    if (root.bar) root.bar.run("omarchy-system reboot")
  }

  // Remember the repair for this boot only; a later boot's ID no longer
  // matches, so the pending state clears itself.
  function markRebootPending() {
    if (root.bootId === "") return
    markPending.command = [
      "bash", "-c",
      'mkdir -p "$1" || exit 0\n' +
      'printf %s "$2" > "$1/secure-boot-repair-pending"',
      "secure-boot-pending", root.stateDir, root.bootId
    ]
    markPending.running = true
  }

  function openSetup() {
    popupOpen = false
    if (root.bar) root.bar.run("omarchy-launch-floating-terminal-with-presentation omarchy-setup-security-secure-boot")
  }

  function checkAgain() {
    firmware.refresh()
  }

  onPopupOpenChanged: if (popupOpen) firmware.refresh()

  Component.onCompleted: {
    if (!previewing && !rebootPending && (firmware.state === "lapsed" || firmware.state === "off"))
      notifyArmed = true
  }

  Process {
    id: markPending
    onExited: root.pendingFile.reread()
  }

  Timer {
    interval: 2500
    running: root.notifyArmed
    repeat: false
    onTriggered: {
      root.notifyArmed = false
      root.notifyState()
    }
  }

  // One alert per boot: a firmware change is easily missed as a red icon, so
  // say it out loud. The marker holds the boot id, so a reload or a second
  // monitor's widget does not repeat it, and a repair that leaves Secure Boot
  // off until reboot cannot turn into a second, contradictory alert. flock
  // keeps two instances from both sending.
  function notifyState() {
    // The preview state exists to look at, never to alert from.
    if (previewing) return
    notify.command = [
      "bash", "-c",
      'd="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy"\n' +
      'mkdir -p "$d" || exit 0\n' +
      'exec 9>"$d/secure-boot-notify.lock"\n' +
      'flock -n 9 || exit 0\n' +
      'boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"\n' +
      '[ -n "$boot" ] || exit 0\n' +
      'marker="$d/secure-boot-notified"\n' +
      '[ "$(cat "$marker" 2>/dev/null)" = "$boot" ] && exit 0\n' +
      'omarchy-notification-send --app-name "Secure Boot Monitor" -g "$3" -u critical --transient "$1" "$2" || exit 0\n' +
      'printf %s "$boot" > "$marker"',
      "secure-boot-notify", strings.t("notify." + firmware.state + ".title"),
      strings.t("notify." + firmware.state + ".body"),
      firmware.state === "lapsed" ? "󰌿" : "󱙱"
    ]
    notify.running = true
  }

  // A critical alert that was never dismissed is restored after a reboot,
  // where it can describe a problem already fixed. Once the firmware is
  // healthy, take any of our alerts out of the deck and history.
  Timer {
    interval: 4000
    // Clear old alerts from the real firmware state even while previewing.
    running: firmware.state === "on" || firmware.state === "audit"
    repeat: false
    onTriggered: root.dismissStaleAlerts()
  }

  function dismissStaleAlerts() {
    dismiss.command = [
      "bash", "-c",
      'omarchy notification dismiss "$1" >/dev/null 2>&1 || true\n' +
      'omarchy notification dismiss "$2" >/dev/null 2>&1 || true',
      "secure-boot-dismiss", strings.t("notify.lapsed.title"), strings.t("notify.off.title")
    ]
    dismiss.running = true
  }

  Process {
    id: dismiss
  }

  // The card is open while a repair runs, but its result is worth keeping in
  // the notification history too: a failure explains itself there.
  function notifyOutcome() {
    if (outcome === "done") {
      notify.command = [
        "omarchy-notification-send", "--app-name", "Secure Boot Monitor", "-g", "󰌾", "-u", "normal", "--transient",
        strings.t("notify.fixed"), strings.t("notify.fixedBody")
      ]
    } else if (outcome === "failed") {
      notify.command = [
        "omarchy-notification-send", "--app-name", "Secure Boot Monitor", "-g", "󰌿", "-u", "critical", "--transient",
        strings.t("notify.repairFailed"), failure !== "" ? failure : strings.t("repair.failedHint")
      ]
    } else {
      return
    }
    notify.running = true
  }

  Process {
    id: notify
    onExited: function(exitCode) {}
  }

  Process {
    id: repair
    stdout: StdioCollector { id: repairOut; waitForEnd: true }
    stderr: StdioCollector { id: repairErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.repairing = false
      if (exitCode === 0) {
        root.outcome = "done"
        root.repairPending = true
        root.markRebootPending()
        firmware.refresh()
        // The variables can be written a moment after the tool exits.
        Qt.callLater(firmware.refresh)
      } else if (exitCode === 126) {
        root.outcome = "dismissed"
      } else if (exitCode === 127) {
        root.outcome = "denied"
      } else {
        root.outcome = "failed"
        root.failure = Firmware.lastLine(repairErr.text || repairOut.text, 140)
      }
      root.notifyOutcome()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.iconFor(root.secureState)
    active: root.secureState === "lapsed" || root.secureState === "off" || root.secureState === "audit" || root.secureState === "pending"
    // Audit mode is on but not enforcing, and a pending reboot waits: a
    // caution, not the urgent red.
    activeColor: (root.secureState === "audit" || root.secureState === "pending")
      ? Commons.Color.warning : (root.bar ? root.bar.urgent : Commons.Color.urgent)
    // Nothing was read, so draw the unknown state faint rather than alarming.
    dimmed: root.secureState === "unknown" || root.secureState === "unsupported"
    tooltipText: strings.t("tooltip." + root.secureState)
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.checkAgain()
      else root.popupOpen = !root.popupOpen
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Commons.Style.space(320))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Commons.Style.space(10)

      Row {
        width: parent.width
        spacing: Commons.Style.space(10)

        Text {
          id: heroIcon
          textFormat: Text.PlainText
          text: root.iconFor(root.secureState)
          color: root.stateColor
          font.family: Commons.Style.font.family
          font.pixelSize: Commons.Style.font.display
        }

        Text {
          width: parent.width - heroIcon.width - Commons.Style.space(10)
          textFormat: Text.PlainText
          text: strings.t("title." + root.secureState)
          color: Commons.Color.popups.text
          font.family: Commons.Style.font.family
          font.pixelSize: Commons.Style.font.subtitle
          font.bold: true
          wrapMode: Text.WordWrap
        }
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.bodyText()
        color: Commons.Color.muted
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.bodySmall
        wrapMode: Text.WordWrap
        lineHeight: 1.15
      }

      Column {
        width: parent.width
        spacing: Commons.Style.space(3)
        visible: root.detailRows.length > 0

        Repeater {
          model: root.detailRows
          delegate: Row {
            width: parent.width
            spacing: Commons.Style.space(8)

            Text {
              width: Math.round(parent.width * 0.4)
              textFormat: Text.PlainText
              text: modelData.label
              color: Commons.Color.muted
              font.family: Commons.Style.font.family
              font.pixelSize: Commons.Style.font.caption
              elide: Text.ElideRight
            }
            Text {
              width: parent.width - Math.round(parent.width * 0.4) - Commons.Style.space(8)
              textFormat: Text.PlainText
              text: modelData.value
              color: Commons.Color.popups.text
              font.family: Commons.Style.font.family
              font.pixelSize: Commons.Style.font.caption
              elide: Text.ElideRight
            }
          }
        }
      }

      Text {
        width: parent.width
        visible: root.showRepair
        textFormat: Text.PlainText
        text: strings.t("repair.hint")
        color: Commons.Color.muted
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.caption
        wrapMode: Text.WordWrap
        lineHeight: 1.15
      }

      Button {
        width: parent.width
        visible: root.showRepair
        text: strings.t("repair.action")
        bordered: true
        onClicked: root.repairKeys()
      }

      Text {
        width: parent.width
        visible: root.outcome === "dismissed" || root.outcome === "denied"
        textFormat: Text.PlainText
        text: strings.t("repair." + root.outcome)
        color: Commons.Color.muted
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.caption
        wrapMode: Text.WordWrap
      }

      Text {
        width: parent.width
        visible: root.outcome === "failed"
        textFormat: Text.PlainText
        text: strings.t("repair.failed")
        color: Commons.Color.urgent
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.bodySmall
        wrapMode: Text.WordWrap
      }

      Text {
        width: parent.width
        visible: root.outcome === "failed" && root.failure !== ""
        textFormat: Text.PlainText
        text: root.failure
        color: Commons.Color.muted
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.caption
        wrapMode: Text.WordWrap
      }

      Text {
        width: parent.width
        visible: root.outcome === "failed"
        textFormat: Text.PlainText
        text: strings.t("repair.failedHint")
        color: Commons.Color.muted
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.caption
        wrapMode: Text.WordWrap
        lineHeight: 1.15
      }

      Button {
        width: parent.width
        visible: root.showReboot
        text: strings.t("reboot.action")
        bordered: true
        onClicked: root.rebootNow()
      }

      Button {
        width: parent.width
        visible: root.showSetup
        text: strings.t("setup.action")
        bordered: true
        onClicked: root.openSetup()
      }

      Button {
        width: parent.width
        text: strings.t("check.action")
        bordered: false
        leftAlign: true
        onClicked: root.checkAgain()
      }
    }
  }
}
