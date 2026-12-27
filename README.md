# Realme 5 Pro Android 17 builds

Unofficial LineageOS 24.0 and LineageOS Recovery for the Realme 5 Pro (RMX1971).

Download the ROM, the standalone F.06 recovery image, and their SHA-256 checksums from the [release](https://github.com/vipins5/RMX1971-Android17/releases/tag/rmx1971-20261226).

Use the standalone F.06 recovery asset on Realme UI 2.0 F.06. It contains the firmware-detection fix for the ROM installer. The original recovery inside the December 25 ROM ZIP predates that fix. Android 17 has since been installed on the test RMX1971.

## Automatic updates

The [LineageOS OTA workflow](https://github.com/vipins5/RMX1971-Android17/actions/workflows/lineage-ota.yml) runs on the **10th of each month at 02:23 UTC**. It starts the Azure builder when it is deallocated, syncs the source, preserves local build fixes, and builds an update when the source changes. It checks the OTA certificate against the installed release and verifies the uploaded ROM checksum before advertising the update. The workflow deallocates the builder after the run, including after build failures. It leaves an already running VM alone.

Install the first **ota-** release once through recovery to enroll an existing installation in this project's update feed. Later builds appear under **Settings → System → Updater**. The updater can check for packages automatically. Select **Install** on the phone when ready.

The workflow also supports **Run workflow** with **build** to sync and build on demand, **snapshot** to build the current Azure checkout, and **smoke** to test VM startup and shutdown. A source conflict stops the build and retains the local changes for review. GitHub can disable scheduled workflows after 60 days of public repository inactivity. Re-enable the workflow from its Actions page if that happens.

The Azure build disk and signing keys are retained across deallocations. Deallocation stops VM compute billing. Disks and other retained resources can still incur charges.
