#!/usr/bin/env bash
set -euo pipefail

base=/mnt/android-build
serial="${OTA_RUN_ID:?missing build ID}"
[[ "$serial" =~ ^[0-9]+-[0-9]+$ ]]
[[ "${OTA_SYNC:?missing sync setting}" =~ ^(true|false)$ ]]
[[ "${OTA_PREVIOUS_SOURCE:-}" =~ ^([a-f0-9]{64})?$ ]]
[[ "${OTA_RESUME_RUN:-}" =~ ^([0-9]+-[0-9]+)?$ ]]
[[ "${OTA_USB_TEST:-false}" =~ ^(true|false)$ ]]
[[ "${OTA_USB_REPACKAGE:-false}" =~ ^(true|false)$ ]]
[[ $(id -un) == rombuilder ]]
mountpoint -q "$base"
cd "$base/lineage-24.0"

exec 9>"$base/logs/workflow.lock"
flock -n 9
result="$base/logs/ota/$serial"
mkdir -p "$result"
log="$result/build.log"
exec 3>&1
exec >"$log" 2>&1
kernel="$base/lineage-24.0/kernel/realme/sdm710"
board_patch="$result/usb-board.patch"
kernel_patched=false
finish() {
    local code=$?
    if "$kernel_patched" && ! git -C "$kernel" apply --reverse "$board_patch"; then
        printf 'Could not restore the kernel source after the build.\n' >&2
        code=1
    fi
    if ((code)); then tail -c 2900 "$log" >&3; fi
    exit "$code"
}
trap finish EXIT
export GIT_TERMINAL_PROMPT=0 LC_ALL=C

# Verify the existing signing identity. Keys stay on the VM.
expected_cert=0d8b6336ddcbf3a2befd4bb3f3ab28a411e1358b7ffc58793cf0d9199e08236b
test -s .android-certs/releasekey.pk8
fingerprint=$(openssl x509 -in .android-certs/releasekey.x509.pem -outform DER | sha256sum)
[[ "${fingerprint%% *}" == "$expected_cert" ]]

if [[ "${OTA_USB_REPACKAGE:-false}" == true ]]; then
    /bin/bash "$result/repackage-usb-ota.sh" "$result"
    rom="$result/$(cat "$result/package.filename")"
    source_hash=$(cat "$result/source.sha256")
elif [[ -n "${OTA_RESUME_RUN:-}" ]]; then
    [[ "$OTA_SYNC" == false && "$OTA_RESUME_RUN" != "$serial" ]]
    compiled="$base/logs/ota/$OTA_RESUME_RUN"
    test ! -e "$compiled/usb-test.patch" && test ! -e "$compiled/boot-only"
    source_hash=$(cat "$compiled/source.sha256")
    [[ "$source_hash" =~ ^[a-f0-9]{64}$ ]]
    grep -q '#### build completed successfully' "$compiled/build.log"
    printf 'Validating the signed OTA from run %s.\n' "$OTA_RESUME_RUN"
else
compiled="$result"
printf 'Preparing the RMX1971 checkout (%s sync).\n' "$OTA_SYNC"

# Keep every local device fix and leave conflicted stashes recoverable.
python3 - "$OTA_SYNC" "$result/source.sha256" <<'PY'
import hashlib
import pathlib
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor


def output(args, cwd=None):
    return subprocess.check_output(args, cwd=cwd)


def is_dirty(path):
    if output(["git", "diff", "--name-only", "--diff-filter=U"], path):
        raise SystemExit(f"Resolve the outstanding Git conflict in {path} before syncing")
    if output(["git", "--no-optional-locks", "status", "--porcelain", "--untracked-files=normal"], path):
        return path
    return None

dirty = ["device/realme/RMX1971"]
if sys.argv[1] == "true":
    paths = output(["repo", "list", "-p"]).decode().splitlines()
    with ThreadPoolExecutor(max_workers=8) as workers:
        dirty = [path for path in workers.map(is_dirty, paths) if path]
    stashes = []
    try:
        for path in dirty:
            subprocess.run(["git", "stash", "push", "--include-untracked",
                            "-m", "RMX1971 automatic ROM update"], cwd=path, check=True)
            stash = output(["git", "rev-parse", "refs/stash"], path).decode().strip()
            stashes.append((path, stash))
        subprocess.run(["repo", "sync", "-c", "-j4", "--no-clone-bundle",
                        "--retry-fetches=3"], check=True)
    finally:
        failures = []
        for path, stash in stashes:
            restored = subprocess.run(["git", "stash", "apply", "--index", stash], cwd=path)
            if restored.returncode:
                failures.append(path)
                continue
            if output(["git", "rev-parse", "refs/stash"], path).decode().strip() == stash:
                subprocess.run(["git", "stash", "drop", "stash@{0}"], cwd=path, check=True)
        if failures:
            raise SystemExit("Local changes need review after sync; stash retained: " + ", ".join(failures))
else:
    is_dirty(dirty[0])

config = pathlib.Path("device/realme/RMX1971/device.mk")
uri = "https://raw.githubusercontent.com/vipins5/RMX1971-Android17/main/ota/RMX1971.json"
line = f"PRODUCT_PRODUCT_PROPERTIES += lineage.updater.uri={uri}"
data = config.read_text()
if "lineage.updater.uri" not in data:
    with config.open("a") as handle:
        handle.write(f"\n# Update feed for this RMX1971 build.\n{line}\n")
elif line not in data.splitlines():
    raise SystemExit("The RMX1971 tree already configures a different OTA feed")

if sys.argv[1] == "true":
    revisions = output(["repo", "manifest", "-r"])
else:
    revisions = output(["git", "rev-parse", "HEAD"], config.parent)
digest = hashlib.sha256(revisions)
for name in sorted(set(dirty) | {str(config.parent)}):
    digest.update(name.encode())
    digest.update(output(["git", "diff", "--binary", "HEAD"], name))
    untracked = output(["git", "ls-files", "--others", "--exclude-standard", "-z"], name)
    for filename in sorted(filter(None, untracked.split(b"\0"))):
        digest.update(filename)
        file = pathlib.Path(name, filename.decode())
        if file.is_symlink():
            digest.update(str(file.readlink()).encode())
        else:
            with file.open("rb") as handle:
                digest.update(hashlib.file_digest(handle, "sha256").digest())
pathlib.Path(sys.argv[2]).write_text(digest.hexdigest() + "\n")
PY
source_hash=$(printf '%s\n%s\n' "$(cat "$result/source.sha256")" "$(sha256sum "$board_patch" | cut -d' ' -f1)" |
    sha256sum | cut -d' ' -f1)
printf '%s\n' "$source_hash" >"$result/source.sha256"
if [[ "$OTA_SYNC" == true && "$source_hash" == "${OTA_PREVIOUS_SOURCE:-}" ]]; then
    printf 'RMX_BUILD_RESULT={"skipped":true}\n' >&3
    exit 0
fi

touch "$result/build-start"
git -C "$kernel" diff --quiet HEAD -- \
    arch/arm64/boot/dts/{18041,18097,18621,19601,19651,qcom}/sdm845-670-usb-common.dtsi
if ! git -C "$kernel" apply --reverse --check "$board_patch" 2>/dev/null; then
    git -C "$kernel" apply "$board_patch"
    kernel_patched=true
    kernel_config=out/target/product/RMX1971/obj/KERNEL_OBJ/.config
    if [[ -f "$kernel_config" ]]; then touch "$kernel_config"; fi
fi
printf 'Compiling with the RMX1971 OEM USB 2.0 device tree settings.\n'
set +eu
source build/envsetup.sh
setup_status=$?
set -e
((setup_status == 0))
breakfast RMX1971 userdebug
if [[ "${OTA_USB_TEST:-false}" == true ]]; then
    touch "$result/boot-only"
    SOONG_NINJA=ninja m -j8 bootimage
    boot=out/target/product/RMX1971/boot.img
    [[ "$boot" -nt "$result/build-start" ]]
    cp --reflink=auto "$boot" "$result/boot.img"
    python3 "$result/verify-usb2-boot.py" "$result/boot.img" "$source_hash" >"$result/result.json"
    (cd "$result"; sha256sum boot.img > SHA256SUMS.txt)
    printf 'RMX_BUILD_RESULT=%s\n' "$(cat "$result/result.json")" >&3
    exit 0
fi
m -j8 bacon
vendor=out/target/product/RMX1971/vendor
test -s "$vendor/bin/hw/android.hardware.sensors@2.0-service.multihal.RMX1971"
grep -Fq 'android.hardware.sensors@2.0-service.multihal.RMX1971' \
    "$vendor/etc/init/android.hardware.sensors@2.0-service-multihal-RMX1971.rc"
test -s "$vendor/etc/vintf/manifest/android.hardware.sensors@2.0-multihal-RMX1971.xml"
fi

# Older named ZIPs can be hard links to the latest OTA and share its mtime.
if [[ "${OTA_USB_REPACKAGE:-false}" != true ]]; then
mapfile -t zips < <(sed -nE 's@.*Package Complete: (out/target/product/RMX1971/lineage-24\.0-[0-9]{8}-UNOFFICIAL-RMX1971\.zip).*@\1@p' \
    "$compiled/build.log" | sort -u)
if [[ "${#zips[@]}" -ne 1 || ! -s "${zips[0]}" || ! "${zips[0]}" -nt "$compiled/build-start" ]]; then
    printf 'The build log did not identify a fresh RMX1971 OTA ZIP.\n' >&2
    exit 1
fi
rom="${zips[0]}"
if [[ -n "${OTA_RESUME_RUN:-}" ]] && ! cmp --silent -- "$rom" out/target/product/RMX1971/lineage_RMX1971-ota.zip; then
    printf 'The requested ZIP does not match the current build output.\n' >&2
    exit 1
fi
cp --reflink=auto "$rom" "$result/"
rom="$result/$(basename "$rom")"
fi
if ! grep -Fqx 'lineage.updater.uri=https://raw.githubusercontent.com/vipins5/RMX1971-Android17/main/ota/RMX1971.json' \
    out/target/product/RMX1971/system/product/etc/build.prop; then
    printf 'The product build properties are missing the RMX1971 OTA feed.\n' >&2
    exit 1
fi
python3 - "$rom" "$source_hash" "$expected_cert" "$result/verify-usb2-boot.py" >"$result/result.json" <<'PY'
import gzip
import hashlib
import json
import pathlib
import re
import runpy
import ssl
import struct
import sys
import zipfile

rom = pathlib.Path(sys.argv[1])
with zipfile.ZipFile(rom) as archive:
    bad_file = archive.testzip()
    if bad_file:
        raise SystemExit(f"Corrupt OTA member: {bad_file}")
    metadata = dict(line.split("=", 1) for line in
                    archive.read("META-INF/com/android/metadata").decode().splitlines() if "=" in line)
    certificate = archive.read("META-INF/com/android/otacert")
    if certificate.startswith(b"-----BEGIN CERTIFICATE-----"):
        certificate = ssl.PEM_cert_to_DER_cert(certificate.decode())
    if hashlib.sha256(certificate).hexdigest() != sys.argv[3]:
        raise SystemExit("The OTA certificate does not match the installed ROM")
    verify_boot = runpy.run_path(sys.argv[4])["verify_boot"]
    verify_boot(archive.read("boot.img"))
    recovery = archive.read("recovery.img")
    if not recovery.startswith(b"ANDROID!"):
        raise SystemExit("Unexpected RMX1971 recovery image")
    kernel_size, _, ramdisk_size = struct.unpack_from("<3I", recovery, 8)
    page_size, header_version = struct.unpack_from("<2I", recovery, 36)
    if page_size != 4096 or header_version != 1:
        raise SystemExit("Unexpected RMX1971 recovery header")
    start = page_size + (kernel_size + page_size - 1) // page_size * page_size
    ramdisk = gzip.decompress(recovery[start:start + ramdisk_size])
    if not all(marker in ramdisk for marker in (b"ro.boot.prjname\0", b"ro.device.latest_fw\0", b"19691\0")):
        raise SystemExit("The bundled recovery lacks the F.06 firmware detection markers")

if (metadata.get("ota-type") != "BLOCK" or metadata.get("post-sdk-level") != "37"
        or "RMX1971" not in metadata.get("pre-device", "").split(",")
        or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", metadata.get("post-security-patch-level", ""))):
    raise SystemExit("Unexpected OTA target, format, SDK or security patch metadata")
with rom.open("rb") as handle:
    digest = hashlib.file_digest(handle, "sha256").hexdigest()
if not 0 < rom.stat().st_size < 2**31:
    raise SystemExit("ROM is outside GitHub's per-asset size limit")
print(json.dumps(dict(filename=rom.name, size=rom.stat().st_size, sha256=digest,
                      datetime=int(metadata["post-timestamp"]), sdk=37,
                      patch_level=metadata["post-security-patch-level"],
                      property_files=metadata.get("ota-property-files", "").strip(),
                      source_sha256=sys.argv[2]), separators=(",", ":")))
PY
(
    cd "$result"
    sha256sum "$(basename "$rom")"
) >"$result/SHA256SUMS.txt"
printf 'RMX_BUILD_RESULT=%s\n' "$(cat "$result/result.json")" >&3
