# Releasing Escriba

A release is a tag. Pushing a `v*` tag runs `.github/workflows/release.yml`, which builds the app, signs it with the Developer ID certificate and hardened runtime, notarizes and staples the app and the .dmg, and publishes a GitHub Release with the .dmg and its SHA-256.

## Cutting a release

```sh
git tag v0.2.0
git push origin v0.2.0
```

Every release run first runs the EscribaCore tests on the tagged commit. CI tests pull requests only, so this is where `main` itself is tested. A failure stops the release before anything is built.

The tag sets the version (`CFBundleShortVersionString`, without the `v`). The build number (`CFBundleVersion`) is the workflow's run number, so it only goes up. Sparkle compares build numbers, not versions.

A final release, such as `v0.2.0`:

1. Publishes a GitHub Release with `Escriba-0.2.0.dmg`, `Escriba-0.2.0.dmg.sha256` and `appcast.xml`.
2. Updates `Casks/escriba.rb` in [emcifuentesc/homebrew-escriba](https://github.com/emcifuentesc/homebrew-escriba).

A tag with a pre-release suffix, such as `v0.2.0-rc.1`, publishes a GitHub **pre-release** and leaves the cask alone. Installed apps don't see it (see below).

Re-running a failed release workflow is safe. It reuses the existing GitHub Release, replaces its assets, and skips the cask commit if nothing changed.

## Dry runs

Run the Release workflow from the Actions tab (`workflow_dispatch`), or open a pull request that touches `release.yml`, `scripts/release/` or `project.yml`. A dry run builds, signs, notarizes, staples and verifies, then keeps the .dmg and the rendered cask as a workflow artifact for 14 days. It publishes nothing.

## How updates reach users

Sparkle reads its feed from `SUFeedURL` in `project.yml`:

```
https://github.com/emcifuentesc/escriba/releases/latest/download/appcast.xml
```

GitHub redirects `releases/latest` to the newest release that is not a pre-release, so the appcast needs no hosting of its own, and pre-releases never reach installed apps. Each release's `appcast.xml` holds that one release, and its enclosure carries an EdDSA signature that the workflow checks against `SUPublicEDKey` before publishing. Sparkle checks once a day by default and from Settings → Updates.

The Homebrew cask declares `auto_updates true`, so `brew upgrade` leaves updating to Sparkle.

## Secrets

Set in the repository's Actions secrets. None is printed in logs.

| Secret | Purpose |
| --- | --- |
| `DEVELOPER_ID_P12` | Base64 of the "Developer ID Application: Snakebird Holdings, S.A. (B44627PHM2)" certificate and private key, exported as .p12. Imported into a temporary keychain that is deleted at the end of the run. |
| `DEVELOPER_ID_P12_PASSWORD` | The .p12's password. |
| `NOTARY_KEY_P8` | Contents of the App Store Connect API key (.p8) that `notarytool` uses. |
| `NOTARY_KEY_ID` | That key's ID. |
| `NOTARY_ISSUER_ID` | The App Store Connect issuer ID. |
| `SPARKLE_ED_PRIVATE_KEY` | Sparkle EdDSA private key, as exported by `generate_keys -x` (Sparkle 2.10.1). Signs the .dmg and the appcast. Its public half is `SUPublicEDKey` in `project.yml`. |
| `HOMEBREW_TAP_DEPLOY_KEY` | SSH private key of a deploy key with write access to `emcifuentesc/homebrew-escriba`. |

Losing the Sparkle private key strands installed apps: they reject updates signed with any other key. It also lives in the maintainer's login Keychain (account `escriba`).

## Building on the runner

Releases build on the `xcode-27` runner with Xcode 27.2. Xcode 26, the only Xcode on `macos-latest`, compiles cohere-metal's `.metal` kernels into a library instead of copying the sources the engine compiles at runtime, and the app then fails to load the model. `scripts/release/check-kernels.swift` resolves the kernels the way cohere-metal's `Bundle.module` does. It runs on the built app and again on the app inside the .dmg, so a build without them fails before anything is published.

`scripts/release/build-app.sh` signs Sparkle's nested helpers, the resource bundles and the app inside out, with hardened runtime and a secure timestamp.

To build and sign locally with the certificate in your login keychain:

```sh
scripts/release/build-app.sh 0.2.0 1 "Developer ID Application: Snakebird Holdings, S.A. (B44627PHM2)" /tmp/escriba-release
```
