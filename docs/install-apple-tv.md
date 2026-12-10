# Installing on an Apple TV

The TV build is sideloaded, not shipped through the App Store. `tools/tvos-ipa.sh`
produces an **unsigned** `.ipa`; a sideloading tool re-signs it with your own
Apple ID and installs it over AFC. This page is the flow that was actually used,
including the parts that are easy to get wrong.

## What you need

- Xcode 26 with the tvOS 26 SDK. There is no Xcode project — the script drives
  `swiftc` directly.
- An Apple TV on the same network, **paired** with the sideloading tool
  (RPPairing). A stale pairing looks like an install task that never finishes.
- A sideloading tool. [atvloadly](https://github.com/bitxeno/atvloadly) is what
  this project used; Xcode's *Devices* window works too.
- A free Apple ID is enough. Its signatures last **7 days**; refresh before they
  lapse or the app stops launching.

The first build needs the signing constants — see
[building.md](building.md#required-first-step-signing-constants).

## 1. Build

```bash
./tools/tvos-ipa.sh          # device build -> build/KinoTV.ipa
./tools/tvos-ipa.sh sim      # simulator build -> build/KinoTV-sim.app
```

The simulator slice cannot be installed on a TV: it is a simulator build with
`-DDEBUG`.

## 2. Check the package before you install it

```bash
unzip -l build/KinoTV.ipa | head -8
rm -rf /tmp/ipacheck && mkdir -p /tmp/ipacheck
unzip -q build/KinoTV.ipa -d /tmp/ipacheck
plutil -p /tmp/ipacheck/Payload/KinoTV.app/Info.plist \
  | grep -E "CFBundleVersion|CFBundleIdentifier"
```

`CFBundleVersion` is a timestamp written by the build script. It is the only
credential that ties "what is on the TV" to "what I just built" — the
sideloading tool does not hand the installed bundle back.

## 3. Install through atvloadly's HTTP API

atvloadly runs a small API on its own port (default `5533`). Use it rather than
the web UI: the UI checks certificates first and, when the account has hit its
limit, offers to revoke them — which also kills every app already signed with
that account. The API signs and installs in one step.

```bash
curl -s -X POST "http://<atvloadly-host>:5533/api/install?account=<apple-id>" \
     -F "file=@build/KinoTV.ipa"
```

A queued install answers `{"code":200,"data":{"message":"Install task queued",…}}`.

Details that are not guessable:

| Thing | What it actually is |
| --- | --- |
| file field | `file` — `files`, `ipa`, `ipafile` all answer *either file upload or url parameter is required* |
| account | query parameter only; in the body it answers *account is required* |
| `POST /api/apps` | does not exist (405). Creating and installing is `/api/install` |
| `POST /api/apps/<id>/refresh` | re-pushes the **previously signed** bundle; the uploaded package is ignored (the log says `Skip signing while in refresh mode`). A new build must go through `/api/install` |
| `POST /api/upload` | parses an IPA (field `files`) and returns its metadata; it installs nothing |

## 4. Wait for signing and installation

Signing plus the AFC upload takes about two minutes:

```bash
for i in $(seq 1 30); do
  n=$(curl -s http://<atvloadly-host>:5533/api/apps/installing \
      | python3 -c "import json,sys;print(len(json.load(sys.stdin)['data']))")
  echo "$(date +%H:%M:%S) installing=$n"
  [ "$n" = "0" ] && break
  sleep 8
done
```

Then read the app record — `refreshed_result` must be `true`,
`refreshed_error` `0`, and `expiration_date` should have moved seven days out:

```bash
curl -s http://<atvloadly-host>:5533/api/apps | python3 -c "
import json,sys
for a in json.load(sys.stdin)['data']:
    print(a['ID'], a.get('bundle_identifier'), a.get('refreshed_result'),
          a.get('refreshed_error'), a.get('refreshed_date'), a.get('expiration_date'))"
```

`http://<atvloadly-host>:5533/apps/<id>/log` is the ground truth: it should end
with `Archive bundle progress … AFC upload progress … Installation complete!`.
`Skip signing while in refresh mode` means the TV got the old package.

## 5. Things that bite

- **A reinstall wipes the app container.** Anything that has to survive one
  belongs in the keychain — that is why the sign-in lives in
  `Sources/Kino/Net/SessionVault.swift`. If a reinstall asks for the password
  again, suspect the signer's keychain entitlement before the code.
- **The device screenshot API is unreliable** (`signal: killed` has been seen).
  Judge an install by the app record and the log, not by a screenshot.
- **The device must be paired.** RPPairing, not just "on the network".
- **Seven days.** Free Apple ID signatures expire; reinstall (or refresh, if the
  package has not changed) before that or the icon stops launching.
