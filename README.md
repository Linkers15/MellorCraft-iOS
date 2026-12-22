# MellorCraft for iOS

An iOS app (iOS 15+, iPhone and iPad) that runs MellorCraft v1.8.5 with its heaviest work moved to Swift.

| Swift (`MellorCraft/Engine`, multithreaded) | Original game script (`MellorCraft/Web`, in WKWebView) |
|---|---|
| World generation, all three dimensions and all world types | Rendering (WebGL), menus, touch controls |
| Chunk meshing, with smaller GPU buffers | Mobs, physics, crafting, weather, multiplayer |
| Saves, file export, bundled files | |

If the Swift engine ever fails, the page falls back to its original JavaScript engine.

## Build the IPA on GitHub

1. Create an empty GitHub repository and push the contents of this folder to its root (`.github` included).
2. Open **Actions → Build IPA**. When the run finishes, download the **MellorCraft-unsigned** artifact and unzip it to get `MellorCraft-unsigned.ipa`.

An unsigned IPA does not install by itself. Tools such as Sideloadly or AltStore sign it with your Apple ID while installing.

## Sign it on GitHub

You need a signing certificate and a provisioning profile from an Apple Developer account. Add these under
**Settings → Secrets and variables → Actions**, then run the workflow again. It also produces **MellorCraft-signed**.

| Secret | Value |
|---|---|
| `BUILD_CERTIFICATE_BASE64` | Your `.p12` certificate with its private key, base64 encoded |
| `P12_PASSWORD` | The password of the `.p12` |
| `BUILD_PROVISION_PROFILE_BASE64` | Your `.mobileprovision` file, base64 encoded |

On a Mac, `base64 -i certificate.p12 | pbcopy` copies the encoded value. The bundle id is taken from the profile, so any
app id works. For development and ad hoc profiles, your device must be listed in the profile.

## Music

The web page refers to 12 `.mp3` files that are not part of the HTML. Copy them, with their original names, to
**Files → On My iPhone → MellorCraft → Music**, or add them to `MellorCraft/Web` before building.

## Moving worlds

Export a world in the browser version and import it in the app, or the other way round. The format is the same.

## Updating the game

```
python3 Tools/port_web.py path/to/new-mellorcraft.html
```

This connects a new HTML version to the Swift engine and stops if a line it depends on has changed. If the new version
changes world generation or block shapes, update `MellorCraft/Engine` too.

## Development

- `Tools/dev-server.sh` runs the game in a desktop browser on the Swift engine (add `?js` to the address for the original engine).
- `Tools/EngineCheck` compares generated chunks with 198 recorded from the original JavaScript. The workflow runs it as a separate job.
