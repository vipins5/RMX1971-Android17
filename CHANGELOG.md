# RMX1971 changelog

## 2026-12-28 · LineageOS 24.0 USB OTA

- Restores the OEM USB 2.0 configuration in all six RMX1971 device trees. On the test phone, Windows detected File Transfer and wired ADB at 480 Mbps. A 1 MiB file transferred in both directions over ADB with matching SHA-256 checksums.
- Packages the tested boot image and standalone F.06 LineageOS Recovery with the retained December 27 Android files. The full OTA passed Android's compatibility check and uses the same signing certificate as the December 27 OTA. The Android security patch level is `2026-11-01`.
- The patched boot image was tested on the phone with the December 27 system. Installation of the full December 28 ZIP on a phone is still pending. [December 28 OTA release](https://github.com/vipins5/RMX1971-Android17/releases/tag/ota-20261228-52382780570-1)

## Device checks and upstream fixes under review

- **Battery percentage.** LineageOS hides the number by default. To show it, open **Settings → System → Status bar → Battery percentage** and choose **Next to the icon**. The test RMX1971 reported a changing battery level, and the selected display preference was saved. [LineageOS status bar settings](https://github.com/LineageOS/android_packages_apps_LineageParts/blob/lineage-24.0/res/xml/status_bar_settings.xml)
- **System services.** On the December 27 build with the USB test boot image, Android registered the sensor, GNSS, Wi-Fi, telephony, audio, and camera services. The sampled logs showed no core system crash or ANR. Camera capture, call audio, and Bluetooth pairing still need hands-on tests.
- **Health HAL build warning.** The Realme vendor package and Android's generic Health 2.1 module install a manifest and init script to the same paths. The running phone has an active Health 2.1 service and reported changing battery telemetry. The duplicate rules still need cleanup and regression testing.
- **Updater.** The build source already includes upstream fixes for keeping stale updates out of the list and using the default HTTP user agent for ranged downloads. LineageOS 24.0 can update recovery on the next boot after a non-A/B OTA. [Stale update fix](https://github.com/LineageOS/android_packages_apps_Updater/commit/14d81913) · [HTTP fix](https://github.com/LineageOS/android_packages_apps_Updater/commit/2edf6b64) · [LineageOS changelog](https://lineageos.org/Changelog-32/)
- **Assisted GPS.** GNSS and network-location providers are registered, and the test phone has the relevant Google Play services location permissions. A separate upstream Qualcomm assisted-GPS report is open, and its proposed changes are still in review. The RMX1971 has not been checked for that specific cold-start failure. [LineageOS issue #1224](https://github.com/LineageOS/issues/issues/1224) · [Proposed changes](https://review.lineageos.org/q/topic:xtra-sett)
- **Audio and status icons.** Upstream fixes for empty audio policy cache entries and a stale firewall status icon are absent from the current source snapshot. Neither symptom has been reproduced on the test RMX1971. [Audio fix](https://github.com/LineageOS/android_frameworks_base/commit/a50a09ec) · [Firewall icon fix](https://github.com/LineageOS/android_frameworks_base/commit/a13cf5bf)

## 2026-12-27 · LineageOS 24.0 OTA

- Added this repository's update feed to LineageOS Updater.
- Published a signed Android 17 package using the same OTA certificate as the December 25 build. The security patch level is 2026-11-01.
- Upgraded the test RMX1971 from the December 25 ROM using the standalone December 26 F.06 recovery. Verified Android booted and reported this repository’s OTA feed. See the [release](https://github.com/vipins5/RMX1971-Android17/releases/tag/ota-20261227-52070111937-1) for installation instructions.
- Wired USB debugging still fails on the December 27 build. The test phone selects device-tree overlay 48, which omits the OEM USB 2.0 settings present in the other overlays. A [USB board configuration candidate](patches/rmx1971-usb2-device-tree.patch) restores those settings in the base device tree for testing.

## 2026-12-25 · LineageOS 24.0 and standalone F.06 recovery

- Booted Android 17 successfully on the Realme 5 Pro. The standalone LineageOS Recovery includes a firmware detection correction for Realme UI 2.0 F.06.
- **Sensor HAL packaging.** The build uses an RMX1971-specific sensor executable, init service, and VINTF manifest. These replace the conflicting generic sensor HAL that previously caused duplicate build outputs.
- **GPS and network location.** GPS Test obtained a GNSS fix in 7.4 seconds, and Android recorded 24 location reports. Precise, approximate, and background location permissions were granted to Google Play services on the test phone. Network-assisted location was not tested separately. These permission grants are device settings and are not included in the ROM ZIP.
- **Wired USB debugging.** The Qualcomm DWC3 kernel driver timed out while enabling the USB control endpoint, before the tested Windows laptop could enumerate the phone. The failure was reproduced with ADB only and with File Transfer plus ADB. Wireless debugging worked as a workaround.
- The [USB2 PHY backport](patches/dwc3-usb2-endpoint-lpm.patch) compiled and booted on an RMX1971. The patched DWC3 driver still timed out enabling `ep0out` after reconnecting the cable. Windows could not enumerate the phone, and Wi-Fi ADB remained available. The [candidate build](https://github.com/vipins5/RMX1971-Android17/actions/runs/52115897564) remains a draft.
