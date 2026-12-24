Removing the owner PIN now removes only that profile's enrolled fingerprints.
Native fingerprint IDs are opaque 32-bit values; a set high bit makes Java's
`int` negative. The shared-profile removal guard previously rejected those IDs
with `id > 0`, leaving an enrollment signed for the old credential security ID.
The guard now rejects only zero while retaining unique profile ownership and
metadata checks. Authentication still verifies the signed security ID.

FingerprintService's aggregate removeAll callback now forwards errors once and
suppresses success after an error, allowing LockSettings to finish promptly.

The canonical changes are in
`patches/frameworks_base/0010-secure-space-fingerprint-routing.patch`; the pinned
generation amendment is `tools/secure-space-fingerprint-removal.patch`.
`gen-patches.sh` regenerates the feature from its audited source objects and that
amendment, without incorporating unrelated local edits.

Validation on 2026-11-20: eight host Java and patch-generation regression tests
passed, including the old-code failure with a valid high-bit ID and preservation
of ownership, zero-ID, metadata and multi-sensor completion checks. The rebuilt
services and matching ART preopts/profile/fs-verity sidecars passed artifact and
actual DEX checks. The owner removed the PIN in Settings: the old fingerprint was
removed successfully, and the other three profiles retained their exact template
IDs. After adding the PIN and enrolling again, the user confirmed fingerprint
unlock works. This was a temporary bind-mount trial; no full ROM was built.

Run the host checks against patched sources:

```sh
ROM=/path/to/android python3 -m unittest ci.tests.test_fingerprint_removal ci.tests.test_secure_space_policy_generation -v
```
