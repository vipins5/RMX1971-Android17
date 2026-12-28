# Realme 5 Pro (RMX1971) · LineageOS 24.0 (Android 17)

Unofficial Android 17 ROMs and LineageOS Recovery for the Realme 5 Pro (RMX1971).

## Downloads

- **OTA-enabled LineageOS 24.0 ROM** and SHA-256 checksum. [OTA releases](https://github.com/vipins5/RMX1971-Android17/releases)
- **Standalone LineageOS Recovery for Realme UI 2.0 F.06**, the December 25 ROM, and their SHA-256 checksums. [Recovery and initial ROM release](https://github.com/vipins5/RMX1971-Android17/releases/tag/rmx1971-20261226)

Use the standalone LineageOS Recovery image on F.06. It contains the firmware-detection fix for the ROM installer. The recovery bundled with the December 25 ROM predates that fix. The December 25 ROM has booted successfully on the test RMX1971.

See the [changelog](CHANGELOG.md) for release changes, GPS and network-location test results, and the status of wired USB debugging.

## Automatic updates

The [LineageOS OTA workflow](https://github.com/vipins5/RMX1971-Android17/actions/workflows/lineage-ota.yml) runs on the **10th of each month at 02:23 UTC**. It starts the Azure builder when it is deallocated, syncs the source, preserves local build fixes, and builds an update when the source changes. It checks the OTA certificate against the installed release and verifies the uploaded ROM checksum before advertising the update. The workflow deallocates the builder after the run, including after build failures. It leaves an already running VM alone.

If you are running the December 25 build on Realme UI 2.0 F.06 firmware, boot the standalone F.06 LineageOS Recovery before installing the December 27 OTA-enabled ZIP. After flashing recovery, boot straight into it and confirm that the header shows **20261226** before applying the ZIP. An older recovery can report “Older firmware detected” on a phone that already has F.06. In that case, the installer stops before writing partitions. Retry from the standalone F.06 recovery with your data intact. Both builds use the same OTA signing certificate. [December 27 OTA release](https://github.com/vipins5/RMX1971-Android17/releases/tag/ota-20261227-52070111937-1)

When later builds are published, they appear under **Settings → System → Updater**. The updater can check for packages automatically. Select **Install** on the phone when ready.

The workflow also supports **Run workflow** with **build** to sync and build on demand, **snapshot** to build the current Azure checkout, and **smoke** to test VM startup and shutdown. A source conflict stops the build and retains the local changes for review. GitHub can disable scheduled workflows after 60 days of public repository inactivity. Re-enable the workflow from its Actions page if that happens.

The Azure build disk and signing keys are retained across deallocations. Deallocation stops VM compute billing. Disks and other retained resources can still incur charges.
