# More options in the Recents app menu of Pixel Launcher

Adds these to the menu that opens from an app's name in Recents:

- **Uninstall**, for apps that are not part of the system.
- **Lock in recents**: "Clear all" keeps the app, and a padlock replaces the arrow on its card.
- **Freeform**: opens the app in a floating window of LMOFreeform, which the ROM includes.
- **Kill**: force stops the app and removes its card. It takes the place of "Clear".

Options that cannot work are left out, for example when a permission is missing.

## How it survives launcher updates

`scripts/vendor_gms/0003-add-recents-menu-options.sh` always starts from the launcher in the
`vendor_gms` checkout, so there is no copy of the APK here.

- The launcher's DEX is not changed. ART uses the first definition of a class, so a small DEX goes
  in front with our code and copies of four launcher classes, made from the given APK on every run.
- In these copies five methods are wrapped. Their body stays as it is, under another name.
- Methods are found by class, signature and what calls them. No line numbers, registers, resource
  IDs or obfuscated names are used. Resources are looked up by name at runtime.
- Every launcher class, method and field that our code uses is checked against the APK. The build
  stops with a message when something is missing.
- Every entry point falls back to what the launcher does on its own when an error occurs.

`tests/test_changes.py` simulates launcher updates. It takes a launcher disassembled with
`apktool d -r`.

## Signature and permissions

As with `onyx-smartspace-fix`, the APK keeps Google's signing block. Google did not sign the
modified contents, and the APK only works as part of a ROM image.

Kill needs `FORCE_STOP_PACKAGES` and Freeform needs LMOFreeform's `START_FREEFORM`. The builder adds
both to the manifest and `patches/vendor_gms/0003` to the allowlist of privileged permissions.

## Manual build

Requires Java 21, Python 3, Apktool 3.0.3, the platform `android-37.0` and build tools `36.0.0`.

```bash
python3 build-rom.py original.apk patched.apk
```
