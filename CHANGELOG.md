# RMX1971 changelog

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
