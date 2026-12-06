import QtQuick
import Quickshell.Io
import qs.Commons as Commons
import "Firmware.js" as Firmware

// The firmware's Secure Boot state, read straight from efivarfs: no process,
// no privilege, so the bar can draw it from the first frame after login. The
// files are five bytes each and change only at a boot, so the first read costs
// nothing and a watched reread costs nothing after it.
QtObject {
  id: root

  // On a BIOS boot there is no efivarfs at all. This file is the cheapest
  // sign that this boot came through UEFI, even when the variables themselves
  // are restricted to root.
  property Commons.WatchedFile platformSize: Commons.WatchedFile {
    path: "/sys/firmware/efi/fw_platform_size"
  }

  property Commons.WatchedFile secureBootVar: Commons.WatchedFile {
    path: Firmware.efivarPath("SecureBoot")
  }

  property Commons.WatchedFile setupModeVar: Commons.WatchedFile {
    path: Firmware.efivarPath("SetupMode")
  }

  property Commons.WatchedFile auditModeVar: Commons.WatchedFile {
    path: Firmware.efivarPath("AuditMode")
  }

  property Commons.WatchedFile deployedModeVar: Commons.WatchedFile {
    path: Firmware.efivarPath("DeployedMode")
  }

  // In Setup Mode the platform key has been deleted, so this file is absent.
  property Commons.WatchedFile platformKeyVar: Commons.WatchedFile {
    path: Firmware.efivarPath("PK")
  }

  // How the last read of each variable ended, as "notfound", "unreadable" or
  // "none" (a read succeeded, or none has reported yet). FileView emits its
  // loadFailed(error) signal with a FileViewError.Enum value; only FileNotFound
  // is a verified absence. PermissionDenied (a root-only efivarfs), Unknown and
  // NotAFile all mean the variable could not be read, and an unreadable
  // variable is not an absent one. text alone cannot tell them apart: both a
  // missing file and a failed read leave it empty.
  property string secureBootError: "none"
  property string setupModeError: "none"
  property string auditModeError: "none"
  property string deployedModeError: "none"
  property string platformKeyError: "none"

  // Each failure listener is a property: QtObject has no default property, so
  // a bare Connections child would not be created.
  property Connections secureBootRead: Connections {
    target: root.secureBootVar.reader
    function onLoadFailed(error) {
      root.secureBootError =
        error === FileViewError.Enum.FileNotFound ? "notfound" : "unreadable"
    }
    function onLoaded() { root.secureBootError = "none" }
  }

  property Connections setupModeRead: Connections {
    target: root.setupModeVar.reader
    function onLoadFailed(error) {
      root.setupModeError =
        error === FileViewError.Enum.FileNotFound ? "notfound" : "unreadable"
    }
    function onLoaded() { root.setupModeError = "none" }
  }

  property Connections auditModeRead: Connections {
    target: root.auditModeVar.reader
    function onLoadFailed(error) {
      root.auditModeError =
        error === FileViewError.Enum.FileNotFound ? "notfound" : "unreadable"
    }
    function onLoaded() { root.auditModeError = "none" }
  }

  property Connections deployedModeRead: Connections {
    target: root.deployedModeVar.reader
    function onLoadFailed(error) {
      root.deployedModeError =
        error === FileViewError.Enum.FileNotFound ? "notfound" : "unreadable"
    }
    function onLoaded() { root.deployedModeError = "none" }
  }

  property Connections platformKeyRead: Connections {
    target: root.platformKeyVar.reader
    function onLoadFailed(error) {
      root.platformKeyError =
        error === FileViewError.Enum.FileNotFound ? "notfound" : "unreadable"
    }
    function onLoaded() { root.platformKeyError = "none" }
  }

  // Shown in the card only, so a short vendor and BIOS version identify whose
  // firmware this is when keys need re-enrolling.
  property Commons.WatchedFile biosVendorFile: Commons.WatchedFile {
    path: "/sys/class/dmi/id/bios_vendor"
  }

  property Commons.WatchedFile biosVersionFile: Commons.WatchedFile {
    path: "/sys/class/dmi/id/bios_version"
  }

  readonly property bool uefi: platformSize.text.length > 0 || secureBootVar.text.length > 0
  readonly property int secureBoot: Firmware.efiBool(secureBootVar.text)
  readonly property int setupMode: Firmware.efiBool(setupModeVar.text)
  readonly property int auditMode: Firmware.efiBool(auditModeVar.text)
  readonly property int deployedMode: Firmware.efiBool(deployedModeVar.text)
  // Verified presence only: a key that is really there. This says nothing
  // about absence, which needs a read that failed with FileNotFound; consumers
  // that offer the repair use pkState, not "not hasPlatformKey".
  readonly property bool hasPlatformKey: platformKeyVar.text.length > 0

  // Per variable: "ok" when the text parsed, so the read succeeded; otherwise
  // "notfound" (the variable is verifiably not there, as on older firmware with
  // no AuditMode) or "unreadable" (the read failed for any other reason, or no
  // outcome was captured). Never read a missing value as an absent one.
  readonly property var efiState: ({
    secureBoot: root.secureBoot !== -1 ? "ok" : (root.secureBootError === "notfound" ? "notfound" : "unreadable"),
    setupMode: root.setupMode !== -1 ? "ok" : (root.setupModeError === "notfound" ? "notfound" : "unreadable"),
    auditMode: root.auditMode !== -1 ? "ok" : (root.auditModeError === "notfound" ? "notfound" : "unreadable"),
    deployedMode: root.deployedMode !== -1 ? "ok" : (root.deployedModeError === "notfound" ? "notfound" : "unreadable")
  })

  // "present" (a key is there), "absent" (the read failed with FileNotFound,
  // the only verified absence), "unreadable" (the read failed otherwise) or
  // "unknown" (no outcome captured and nothing read).
  readonly property string pkState: {
    if (platformKeyVar.text.length > 0) return "present"
    if (root.platformKeyError === "notfound") return "absent"
    return root.platformKeyError === "none" ? "unknown" : "unreadable"
  }

  readonly property var values: ({
    uefi: root.uefi,
    secureBoot: root.secureBoot,
    setupMode: root.setupMode,
    auditMode: root.auditMode,
    deployedMode: root.deployedMode
  })

  readonly property string state: Firmware.classify(root.values)
  readonly property string modeKey: Firmware.modeKey(root.values)

  readonly property string firmwareLabel: {
    var vendor = Firmware.cleanLabel(biosVendorFile.text, 24)
    var version = Firmware.cleanLabel(biosVersionFile.text, 20)
    if (vendor !== "" && version !== "") return vendor + " " + version
    return vendor !== "" ? vendor : version
  }

  // Re-read every source after a repair, or when the card is opened. The reads
  // are synchronous, so what the card shows next is the current firmware.
  function refresh() {
    platformSize.reread()
    secureBootVar.reread()
    setupModeVar.reread()
    auditModeVar.reread()
    deployedModeVar.reread()
    platformKeyVar.reread()
    biosVendorFile.reread()
    biosVersionFile.reread()
  }

  // A file's first read can run while this object is still being built, before
  // the Connections above are there to hear a failure. Read once more now that
  // they are, so every variable's read outcome is captured, not just guessed
  // from an empty text.
  Component.onCompleted: root.refresh()
}
