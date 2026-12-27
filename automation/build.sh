#!/usr/bin/env bash
set -euo pipefail

base=/mnt/android-build
serial="${OTA_RUN_ID:?missing build ID}"
[[ "$serial" =~ ^[0-9]+-[0-9]+$ ]]
[[ "${OTA_SYNC:?missing sync setting}" =~ ^(true|false)$ ]]
[[ "${OTA_PREVIOUS_SOURCE:-}" =~ ^([a-f0-9]{64})?$ ]]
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
trap 'code=$?; if ((code)); then tail -c 2900 "$log" >&3; fi' EXIT
export GIT_TERMINAL_PROMPT=0 LC_ALL=C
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
source_hash=$(cat "$result/source.sha256")
if [[ "$OTA_SYNC" == true && "$source_hash" == "${OTA_PREVIOUS_SOURCE:-}" ]]; then
    printf 'RMX_BUILD_RESULT={"skipped":true}\n' >&3
    exit 0
fi

# Verify the existing signing identity before building. Keys stay on the VM.
expected_cert=0d8b6336ddcbf3a2befd4bb3f3ab28a411e1358b7ffc58793cf0d9199e08236b
test -s .android-certs/releasekey.pk8
fingerprint=$(openssl x509 -in .android-certs/releasekey.x509.pem -outform DER | sha256sum)
[[ "${fingerprint%% *}" == "$expected_cert" ]]

touch "$result/build-start"
printf 'Compiling the signed RMX1971 OTA.\n'
set +eu
source build/envsetup.sh
setup_status=$?
set -e
((setup_status == 0))
breakfast RMX1971 userdebug
m -j8 bacon
mapfile -d '' zips < <(find out/target/product/RMX1971 -maxdepth 1 -type f \
    -name 'lineage-24.0-*-UNOFFICIAL-RMX1971.zip' -newer "$result/build-start" -print0)
[[ "${#zips[@]}" -eq 1 ]]
rom="${zips[0]}"
grep -r -l -F 'lineage.updater.uri=https://raw.githubusercontent.com/vipins5/RMX1971-Android17/main/ota/RMX1971.json' \
    --include=build.prop out/target/product/RMX1971/system/product \
    out/target/product/RMX1971/product 2>/dev/null >"$result/updater-properties" \
    || test -s "$result/updater-properties"
cp --reflink=auto "$rom" "$result/"
rom="$result/$(basename "$rom")"
python3 - "$rom" "$source_hash" "$expected_cert" >"$result/result.json" <<'PY'
import hashlib
import json
import pathlib
import re
import ssl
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
printf '%s  %s\n' "$(sha256sum "$rom" | cut -d' ' -f1)" "$(basename "$rom")" >"$result/SHA256SUMS.txt"
printf 'RMX_BUILD_RESULT=%s\n' "$(cat "$result/result.json")" >&3
