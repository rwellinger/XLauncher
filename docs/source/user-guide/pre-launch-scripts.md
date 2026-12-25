# Pre-Launch Scripts

You can run shell scripts before X-Plane launches. This is useful for pre-flight tasks like authenticating on ACARS networks, starting helper utilities, or mounting network drives.

---

## Adding Scripts

Navigate to the **Launch Scripts** tab:

1. Click **Add Script** and select a script file on your disk.
2. Make sure the script has executable permissions (`chmod +x script.sh`).
3. Toggle the script on or off.

---

## Environment Variables

Variables configured in **Settings > Script Environment** are passed to every script.

---

## Updating from a Version with Profiles

Scripts and variables of the profile that was selected are carried over unchanged. Scripts that only belonged to other profiles are added to the list disabled; their variables are not carried over. `XLAUNCHER_PROFILE` is no longer set, so scripts relying on it need to be adapted.

---

## Example: Hoppie ACARS Script

Here is an example script ([`examples/hoppie.sh`](https://github.com/rwellinger/XLauncher/blob/main/examples/hoppie.sh)) that sends an authentication request to the Hoppie ACARS network:

```bash
#!/bin/bash
set -e

# Send POST request to Hoppie with environment variables
curl -s -d "email=${EMAIL}&logon=${HOPPIE_LOGON}&network=${NETWORK}" \
     -X POST https://www.hoppie.nl/acars/system/account.html > /dev/null
```

### Setup in X-Plane Launcher:
- In **Settings > Script Environment**:
  - `EMAIL` = `pilot@example.com`
  - `HOPPIE_LOGON` = `YOUR_HOPPIE_CODE`
  - `NETWORK` = `VATSIM` (or `IVAO`)
- In **Launch Scripts**, add `/path/to/hoppie.sh`
