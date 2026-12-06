import QtQuick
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
  readonly property bool hasPlatformKey: platformKeyVar.text.length > 0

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
}
