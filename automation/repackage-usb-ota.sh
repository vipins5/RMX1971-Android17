#!/usr/bin/env bash
set -euo pipefail

result=$1
target=out/target/product/RMX1971/obj/PACKAGING/target_files_intermediates/lineage_RMX1971-target_files
boot=/mnt/android-build/logs/ota/52364366620-1/boot.img
recovery=/mnt/android-build/lineage-rmx1971-fw-recovery/artifacts/recovery.img
host="$PWD/out/host/linux-x86"
updater_uri=https://raw.githubusercontent.com/vipins5/RMX1971-Android17/main/ota/RMX1971.json
export JAVA_HOME="$PWD/prebuilts/jdk/jdk21/linux-x86"
export PATH="$JAVA_HOME/bin:$host/bin:$PATH"
"$JAVA_HOME/bin/java" -version

# This one-time repack uses the known target-files snapshot and the two images
# that booted on the test phone. It makes the ZIP with Android's release tools.
grep -Fqx 'ro.build.date.utc=1798378540' "$target/SYSTEM/build.prop"
grep -Fqx 'avb_enable=true' "$target/META/misc_info.txt"
sha256sum -c <<CHECKSUMS
b43fb9dc8d22125371fdd94c26c8f2735db64f4ff1fc436679a23d370192e58d  $boot
6199c39a2fdfb7fa90a45af7ed8c682dea45e57bae0deb1e0f46205766d28591  $recovery
CHECKSUMS

staged=$(mktemp -d "$result/target-files.XXXXXX")
printf 'Copying the December 27 RMX1971 target files.\n'
cp -a --reflink=auto "$target/." "$staged/"
cp "$boot" "$staged/IMAGES/boot.img"
cp "$recovery" "$staged/IMAGES/recovery.img"
epoch=$(date -u +%s)
build_date=$(date -u -d "@$epoch" +%Y%m%d)
version="24.0-$build_date-UNOFFICIAL-RMX1971"
rom="lineage-$version.zip"

python3 - "$staged" "$epoch" "$version" "$updater_uri" <<'PY'
import datetime
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
timestamp, version, updater_uri = sys.argv[2:]
date = datetime.datetime.fromtimestamp(int(timestamp), datetime.timezone.utc)
build_date = date.strftime("%a %b %e %H:%M:%S UTC %Y")
display_version = version.replace("24.0-", "24-", 1)
found_version = False
found_display_version = False
found_feed = False
for partition in ("SYSTEM", "PRODUCT", "SYSTEM_EXT"):
    for properties in (root / partition).rglob("build.prop"):
        if properties.is_symlink():
            continue
        original = properties.read_text()
        updated = re.sub(r"(?m)^(ro\.(?:[a-z_]+\.)?build\.date\.utc)=\d+$",
                         lambda match: f"{match[1]}={timestamp}", original)
        updated = re.sub(r"(?m)^(ro\.(?:[a-z_]+\.)?build\.date)=.*$",
                         lambda match: f"{match[1]}={build_date}", updated)
        updated = re.sub(r"(?m)^(ro\.(?:[a-z_]+\.)?build\.version\.incremental)=1798378540$",
                         lambda match: f"{match[1]}={timestamp}", updated)
        updated, count = re.subn(r"(?m)^ro\.lineage\.version=24\.0-\d{8}-UNOFFICIAL-RMX1971$",
                                 f"ro.lineage.version={version}", updated)
        found_version |= count > 0
        updated, count = re.subn(r"(?m)^ro\.lineage\.display\.version=24-\d{8}-UNOFFICIAL-RMX1971$",
                                 f"ro.lineage.display.version={display_version}", updated)
        found_display_version |= count > 0
        found_feed |= f"lineage.updater.uri={updater_uri}" in updated.splitlines()
        if updated != original:
            properties.write_text(updated)

if not found_version or not found_display_version or not found_feed:
    raise SystemExit("The target files lack the expected RMX1971 version or update feed")
system = (root / "SYSTEM/build.prop").read_text().splitlines()
if f"ro.build.date.utc={timestamp}" not in system:
    raise SystemExit("The system build timestamp did not change")
PY

# Rebuild filesystem images and recovery installation data affected by the
# version or boot pair. The releasetools also regenerate signed AVB metadata.
rm -f -- "$staged/IMAGES/"{system,system_ext,product,vendor,vbmeta,vbmeta_system,vbmeta_vendor}.img
printf 'Regenerating system images and recovery installation data.\n'
"$host/bin/add_img_to_target_files" --verbose --path "$host" --add_missing --rebuild_recovery "$staged"
printf 'Signing the full RMX1971 OTA.\n'
"$host/bin/ota_from_target_files" --verbose --path "$host" --backup=true \
    -k .android-certs/releasekey "$staged" "$result/$rom"

python3 - "$result/$rom" "$boot" "$recovery" "$epoch" <<'PY'
import hashlib
import pathlib
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as package:
    for name, path in zip(("boot.img", "recovery.img"), sys.argv[2:4]):
        if hashlib.sha256(package.read(name)).digest() != hashlib.sha256(pathlib.Path(path).read_bytes()).digest():
            raise SystemExit(f"The signed OTA contains an unexpected {name}")
    metadata = package.read("META-INF/com/android/metadata").decode().splitlines()
    if f"post-timestamp={sys.argv[4]}" not in metadata:
        raise SystemExit("The signed OTA timestamp does not match the rebuilt system image")
PY
{
    printf '%s\n' 'RMX1971 December 27 target files (1798378540)'
    sha256sum "$boot" "$recovery" "$result/usb-board.patch"
} | sha256sum | cut -d' ' -f1 >"$result/source.sha256"
printf '%s\n' "$rom" >"$result/package.filename"
rm -r -- "$staged"
