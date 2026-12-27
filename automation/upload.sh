#!/usr/bin/env bash
set -euo pipefail

[[ "${OTA_RUN_ID:?}" =~ ^[0-9]+-[0-9]+$ ]]
[[ "${OTA_RELEASE_ID:?}" =~ ^[0-9]+$ ]]
mountpoint -q /mnt/android-build
cd "/mnt/android-build/logs/ota/$OTA_RUN_ID"
sha256sum --check SHA256SUMS.txt
name=$(python3 -c 'import json; print(json.load(open("result.json"))["filename"])')
[[ "$name" =~ ^lineage-24\.0-[0-9]{8}-UNOFFICIAL-RMX1971\.zip$ ]]

files=("$name" SHA256SUMS.txt)
if [[ -f boot.img ]]; then files+=(boot.img); fi
for file in "${files[@]}"; do
    # Read the protected Run Command parameter via stdin rather than argv.
    printf 'header = "Authorization: Bearer %s"\n' "${OTA_GITHUB_TOKEN:?}" |
        curl --config - --silent --show-error --fail --request POST \
            --connect-timeout 20 --max-time 900 \
            --header 'Accept: application/vnd.github+json' \
            --header 'Content-Type: application/octet-stream' \
            --upload-file "$file" --output /dev/null \
            "https://uploads.github.com/repos/vipins5/RMX1971-Android17/releases/$OTA_RELEASE_ID/assets?name=$file"
    printf 'Uploaded %s\n' "$file"
done
