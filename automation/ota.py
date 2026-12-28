import base64
import datetime
import json
import os
import pathlib
import re
import shlex
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


REPO = "vipins5/RMX1971-Android17"
ROOT = pathlib.Path(__file__).resolve().parent.parent
FEED = ROOT / "ota" / "RMX1971.json"
VM_ID = os.environ["AZURE_VM_ID"]
RUN = os.environ["GITHUB_RUN_ID"] + "-" + os.environ["GITHUB_RUN_ATTEMPT"]
ARM = "https://management.azure.com" + VM_ID
API = "?api-version=2024-07-01"

if not re.fullmatch(r"[0-9]+-[0-9]+", RUN):
    raise SystemExit("Invalid workflow run ID")
if not re.fullmatch(
    r"/subscriptions/[0-9a-fA-F-]+/resourceGroups/RMX1971-BUILD-RG/providers/Microsoft\.Compute/virtualMachines/rmx1971-build",
    VM_ID,
    re.IGNORECASE,
):
    raise SystemExit("Invalid Azure builder resource")


class Azure:
    def __init__(self):
        self.token = None
        self.expires = 0

    def authorization(self):
        if time.monotonic() >= self.expires - 120:
            audience = urllib.parse.quote("api://AzureADTokenExchange", safe="")
            uri = os.environ["ACTIONS_ID_TOKEN_REQUEST_URL"] + "&audience=" + audience
            headers = {"Authorization": "Bearer " + os.environ["ACTIONS_ID_TOKEN_REQUEST_TOKEN"]}
            request = urllib.request.Request(uri, headers=headers)
            with urllib.request.urlopen(request, timeout=30) as response:
                assertion = json.load(response)["value"]
            tenant = os.environ["AZURE_TENANT_ID"]
            form = urllib.parse.urlencode({
                "client_id": os.environ["AZURE_CLIENT_ID"],
                "client_assertion": assertion,
                "client_assertion_type": "urn:ietf:params:oauth:client-assertion-type:jwt-bearer",
                "grant_type": "client_credentials",
                "scope": "https://management.azure.com/.default",
            }).encode()
            uri = f"https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token"
            try:
                with urllib.request.urlopen(uri, form, timeout=30) as response:
                    credential = json.load(response)
            except urllib.error.HTTPError as error:
                result = json.loads(error.read())
                codes = ", ".join(map(str, result.get("error_codes", [])))
                raise RuntimeError(f"Azure federation failed (HTTP {error.code}, Entra codes {codes})") from None
            self.token = credential["access_token"]
            self.expires = time.monotonic() + int(credential["expires_in"])
        return "Bearer " + self.token

    def call(self, method, url, body=None):
        data = json.dumps(body).encode() if body is not None else None
        for attempt in range(4):
            headers = {"Authorization": self.authorization(), "Content-Type": "application/json"}
            request = urllib.request.Request(url, data, headers, method=method)
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    raw = response.read()
                    return json.loads(raw) if raw else {}
            except urllib.error.HTTPError as error:
                if error.code == 401 and attempt == 0:
                    self.expires = 0
                    continue
                if attempt < 3 and method != "put" and error.code in (429, 500, 502, 503, 504):
                    time.sleep(5 * (attempt + 1))
                    continue
                detail = json.loads(error.read()) if error.headers.get_content_type() == "application/json" else {}
                code = detail.get("error", {}).get("code", "")
                raise RuntimeError(f"Azure {method} returned HTTP {error.code} {code}") from None
            except (TimeoutError, urllib.error.URLError):
                if attempt == 3 or method == "put":
                    raise
                time.sleep(5 * (attempt + 1))


arm = Azure().call


def power():
    response = arm("get", ARM + "/instanceView" + API)
    codes = (item["code"] for item in response.get("statuses", []))
    return next((code.removeprefix("PowerState/") for code in codes if code.startswith("PowerState/")),
                "transitioning")


def wait_power(expected, seconds=300):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        if power() == expected:
            print(f"VM power state: {expected}.", flush=True)
            return
        time.sleep(10)
    raise SystemExit(f"VM did not reach {expected}")


def command_url(label):
    return ARM + f"/runCommands/ota-{label}-{RUN}" + API


def guest(label, source, timeout, params=None, protected=None, marker=None):
    body = {
        "location": "eastus2",
        "properties": {
            "source": {"script": source},
            "asyncExecution": True,
            "timeoutInSeconds": timeout,
            "parameters": [{"name": key, "value": value} for key, value in (params or {}).items()],
            "protectedParameters": [
                {"name": key, "value": value} for key, value in (protected or {}).items()
            ],
        },
    }
    url = command_url(label)
    arm("put", url, body)
    deadline = time.monotonic() + timeout + 180
    heartbeat = 0
    while time.monotonic() < deadline:
        response = arm("get", url + "&%24expand=instanceView")
        view = response.get("properties", {}).get("instanceView", {})
        state = view.get("executionState", "Pending")
        logs = view.get("output") or ""
        if state in ("Succeeded", "Failed", "TimedOut", "Canceled", "Cancelled") and (
            marker is None or marker in logs.splitlines()
        ):
            print(logs, end="", flush=True)
            if state != "Succeeded" or view.get("exitCode") != 0:
                print(view.get("error") or "", file=sys.stderr, flush=True)
                raise SystemExit(f"Azure {label} command ended in {state}")
            return logs
        if time.monotonic() >= heartbeat:
            print(f"Azure {label} command: {state}.", flush=True)
            heartbeat = time.monotonic() + 120
        time.sleep(20)
    raise SystemExit(f"Azure {label} command timed out")


def github(method, path, body=None):
    token = os.environ["GH_TOKEN"]
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "User-Agent": "RMX1971-OTA",
        "Content-Type": "application/json",
    }
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request("https://api.github.com" + path, data, headers, method=method)
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.load(response)


def load_feed():
    return json.loads(FEED.read_text(encoding="utf-8"))


def build(sync):
    feed = load_feed()
    previous = feed[0].get("source_sha256", "") if feed else ""
    resume = os.environ.get("OTA_RESUME_RUN", "")
    usb_test = os.environ.get("OTA_USB_TEST") == "true"
    usb_repackage = os.environ.get("OTA_USB_REPACKAGE") == "true"
    if usb_test and (resume or sync != "false"):
        raise SystemExit("A USB test requires a fresh build of the current checkout")
    if usb_repackage and (usb_test or resume or sync != "false" or not feed or feed[0]["datetime"] != 1798338443):
        raise SystemExit("The USB OTA repack requires the original December 27 feed and the retained target files")
    if resume and (sync != "false" or not re.fullmatch(r"[0-9]+-[0-9]+", resume) or resume == RUN):
        raise SystemExit("Resume requires snapshot mode and a previous run ID in ID-attempt format")
    options = {"OTA_RUN_ID": RUN, "OTA_SYNC": sync, "OTA_PREVIOUS_SOURCE": previous,
               "OTA_RESUME_RUN": resume, "OTA_USB_TEST": str(usb_test).lower(),
               "OTA_USB_REPACKAGE": str(usb_repackage).lower()}
    variables = " ".join("--setenv=" + shlex.quote(f"{k}={v}") for k, v in options.items())
    source = (ROOT / "automation" / "build.sh").read_text(encoding="utf-8")
    directory = f"/mnt/android-build/logs/ota/{RUN}"
    patch = (ROOT / "patches" / "rmx1971-usb2-device-tree.patch").read_text(encoding="utf-8")
    verify = (ROOT / "automation" / "verify-usb2-boot.py").read_text(encoding="utf-8")
    repackage = (ROOT / "automation" / "repackage-usb-ota.sh").read_text(encoding="utf-8")
    patch_setup = f"""cat > {directory}/usb-board.patch <<'RMX_USB_PATCH'
{patch}
RMX_USB_PATCH
cat > {directory}/verify-usb2-boot.py <<'RMX_USB_VERIFY'
{verify}
RMX_USB_VERIFY
cat > {directory}/repackage-usb-ota.sh <<'RMX_USB_REPACKAGE_SCRIPT'
{repackage}
RMX_USB_REPACKAGE_SCRIPT
"""
    launcher = f"""#!/bin/bash
set -e
mountpoint -q /mnt/android-build
install -d -o rombuilder -g rombuilder {directory}
cat > {directory}/build.sh <<'RMX_BUILD_SCRIPT'
{source}
RMX_BUILD_SCRIPT
{patch_setup}cat > {directory}/runner.sh <<'RMX_RUNNER'
#!/bin/bash
cd {directory} || exit 1
/bin/bash build.sh > launcher.log 2>&1
code=$?
printf '%s\\n' "$code" > exit.status.tmp
mv exit.status.tmp exit.status
exit "$code"
RMX_RUNNER
chmod 0644 {directory}/build.sh {directory}/runner.sh
systemd-run --unit=rmx1971-ota-{RUN} --uid=rombuilder \\
    --setenv=HOME=/home/rombuilder {variables} /bin/bash {directory}/runner.sh
"""
    guest("launch", launcher, 120)
    deadline = time.monotonic() + 14400
    attempt = 0
    while time.monotonic() < deadline:
        attempt += 1
        marker = f"RMX_PROBE={RUN}-{attempt}"
        probe = f"""#!/bin/bash
echo '{marker}'
cd {directory} || exit 1
if test -s exit.status; then
    printf 'RMX_BUILD_EXIT='
    cat exit.status
    tail -c 2700 launcher.log
else
    systemctl is-active rmx1971-ota-{RUN}.service
    if test -f build.log; then tail -c 1500 build.log; fi
fi
"""
        logs = guest("status", probe, 90, marker=marker)
        exit_line = next((line for line in logs.splitlines() if line.startswith("RMX_BUILD_EXIT=")), None)
        if exit_line:
            if exit_line != "RMX_BUILD_EXIT=0":
                raise SystemExit("The Azure ROM build failed")
            break
        time.sleep(40)
    else:
        raise SystemExit("The Azure ROM build exceeded four hours")
    marker = next(line for line in logs.splitlines() if line.startswith("RMX_BUILD_RESULT="))
    data = json.loads(marker.split("=", 1)[1])
    if data.get("skipped"):
        print("Sources match the latest published build. No new release is needed.", flush=True)
        return
    filename = data["filename"]
    if usb_test and filename != "boot.img":
        raise SystemExit("Unexpected USB test asset")
    if not usb_test and not re.fullmatch(r"lineage-24\.0-\d{8}-UNOFFICIAL-RMX1971\.zip", filename):
        raise SystemExit("Unexpected ROM filename")
    if not usb_test and feed and data["datetime"] <= feed[0]["datetime"]:
        raise SystemExit("The build is not newer than the advertised release")
    if not usb_test and data["datetime"] <= 1798174179:
        raise SystemExit("The build is not newer than the installed RMX1971 release")
    date = datetime.datetime.fromtimestamp(data["datetime"], datetime.timezone.utc).date()
    if usb_test:
        tag = f"usb-board-test-{date:%Y%m%d}-{RUN}"
        name = f"Realme 5 Pro (RMX1971) · USB kernel test · {date}"
        body = (
            "Boot image for testing the RMX1971 OEM USB 2.0 device tree settings. "
            "This draft is excluded from the OTA feed."
        )
    else:
        tag = f"ota-{date:%Y%m%d}-{RUN}"
        name = f"Realme 5 Pro (RMX1971) · LineageOS 24.0 OTA · {date}"
        cache_note = (
            "The OTA was built with Android's release tools using the retained December 27 system "
            "files, the hardware-tested boot image, and the standalone F.06 recovery.\n\n"
            if usb_repackage else ""
        )
        body = (
            "Unofficial LineageOS 24.0 (Android 17) for the Realme 5 Pro (RMX1971).\n\n"
            f"Android security patch level is {data['patch_level']}.\n\n"
            "## Changes\n\n"
            "Restores the OEM USB 2.0 configuration for RMX1971. The patched kernel was tested "
            "on an RMX1971 that selects overlay 48. Windows recognized File Transfer and a wired "
            "ADB shell connected at 480 Mbps.\n\n"
            f"{cache_note}"
            "## Installation\n\n"
            "Use **Settings → System → Updater** on a build already enrolled in this project's OTA feed. "
            "For a manual installation on Realme UI 2.0 F.06, use the standalone LineageOS Recovery from "
            "the [F.06 recovery release](https://github.com/vipins5/RMX1971-Android17/releases/tag/rmx1971-20261226).\n\n"
            "The workflow verifies the OTA signing certificate and the uploaded ZIP's SHA-256 checksum. "
            "Installation on a phone requires a separate test."
        )
    release = github("POST", f"/repos/{REPO}/releases", {
        "tag_name": tag,
        "target_commitish": os.environ["GITHUB_SHA"],
        "name": name,
        "body": body,
        "draft": True,
        "prerelease": True,
    })
    release_id = release["id"]
    source = (ROOT / "automation" / "upload.sh").read_text(encoding="utf-8")
    guest("upload", source, 1200, {"OTA_RUN_ID": RUN, "OTA_RELEASE_ID": str(release_id)},
          {"OTA_GITHUB_TOKEN": os.environ["GH_TOKEN"]})
    assets = github("GET", f"/repos/{REPO}/releases/{release_id}/assets")
    by_name = {item["name"]: item for item in assets if item["state"] == "uploaded"}
    rom = by_name.get(filename, {})
    if rom.get("digest") != "sha256:" + data["sha256"] or rom.get("size") != data["size"]:
        raise SystemExit("GitHub's asset digest or size did not match the VM build")
    if "SHA256SUMS.txt" not in by_name:
        raise SystemExit("GitHub did not confirm the checksum asset")
    if usb_test:
        print(f"USB test draft {tag}: {release['html_url']}", flush=True)
        return
    release = github("PATCH", f"/repos/{REPO}/releases/{release_id}", {"draft": False})
    public_assets = github("GET", f"/repos/{REPO}/releases/{release_id}/assets")
    public_rom = next(item for item in public_assets if item["id"] == rom["id"])
    download_url = f"https://github.com/{REPO}/releases/download/{tag}/{filename}"
    if release["draft"] or public_rom["browser_download_url"] != download_url:
        raise SystemExit("GitHub did not confirm the public ROM download URL")
    print(release["html_url"], flush=True)

    entry = {
        "datetime": data["datetime"],
        "files": [{
            "filename": filename,
            "os_patch_level": data["patch_level"],
            "os_sdk_level": data["sdk"],
            "ota_property_files": data["property_files"],
            "sha256": data["sha256"],
            "size": data["size"],
            "url": download_url,
        }],
        "type": "UNOFFICIAL",
        "version": "24.0",
        "source_sha256": data["source_sha256"],
    }
    FEED.write_text(json.dumps([entry], indent=2) + "\n", encoding="utf-8")
    subprocess.run(["git", "add", "--", str(FEED)], cwd=ROOT, check=True)
    subprocess.run(["git", "-c", "user.name=github-actions[bot]", "-c",
                    "user.email=41898282+github-actions[bot]@users.noreply.github.com",
                    "commit", "-m", f"Advertise RMX1971 OTA {date}"], cwd=ROOT, check=True)
    header = base64.b64encode(f"x-access-token:{os.environ['GH_TOKEN']}".encode()).decode()
    env = os.environ | {
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "http.https://github.com/.extraheader",
        "GIT_CONFIG_VALUE_0": "AUTHORIZATION: basic " + header,
    }
    subprocess.run(["git", "push", "origin", "HEAD:refs/heads/main"], cwd=ROOT, env=env, check=True)
    print("GitHub OTA feed updated.", flush=True)


def main():
    verb = sys.argv[1]
    if verb == "start":
        state = power()
        if state not in ("deallocated", "stopped"):
            raise SystemExit("The build VM is in use. Deallocate it before running this workflow.")
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as handle:
            handle.write("owned=true\n")
        if state == "stopped":
            arm("post", ARM + "/deallocate" + API)
            wait_power("deallocated")
        arm("post", ARM + "/start" + API)
        wait_power("running")
    elif verb == "smoke":
        guest("smoke", "#!/bin/bash\nset -e\nmountpoint -q /mnt/android-build\n"
              "runuser -u rombuilder -- test -d /mnt/android-build/lineage-24.0/.repo\n"
              "runuser -u rombuilder -- test -w /mnt/android-build/logs\n"
              "runuser -u rombuilder -- test -r /mnt/android-build/lineage-24.0/.android-certs/releasekey.pk8\n"
              "printf 'Azure builder and signing directory are ready.\\n'\n", 120)
    elif verb == "build":
        build(sys.argv[2])
    elif verb == "stop":
        try:
            for label in ("smoke", "launch", "status", "build", "upload"):
                try:
                    arm("delete", command_url(label))
                except RuntimeError:
                    pass
        finally:
            arm("post", ARM + "/deallocate" + API)
            wait_power("deallocated")
    else:
        raise SystemExit(f"Unknown operation: {verb}")


if __name__ == "__main__":
    main()
