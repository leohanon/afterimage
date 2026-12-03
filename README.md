# Afterimage

A tiny macOS menu-bar app that adds an **Afterimage** virtual camera. Pick it once in Zoom, then switch between your live webcam and a looping clip of yourself without Zoom ever changing cameras.

- **Live**: passes your real webcam through.
- **Loop**: plays today's clip on repeat. Clips are saved as forward-then-reverse "ping-pong" loops, so there's no visible jump.
- **Record Loop**: shows a small preview just under your camera, counts down from 3, then records 10 s (with the time left and a Stop button, so there's no need to look at the menu bar). You then review the new loop and choose **Use This Loop**, **Retake** or **Discard**; your current loop stays until you choose. Only one loop file is ever kept.
- **Webcam choice follows what's plugged in**: the app remembers the cameras you've picked, in order, and uses the highest-ranked one that's connected, switching as cameras come and go. Picking the built-in camera while your desk camera is unplugged doesn't demote the desk camera.
- The real webcam only runs while some app is actually using Afterimage.
- **Updates itself** (the downloadable build): checks GitHub about once a day, or on **Check for Updates…**, using [Sparkle](https://sparkle-project.org). That check is the only time it connects to the internet; Settings can turn automatic checks off. The Mac App Store build (scheme `AfterimageAppStore`) leaves Sparkle out.
- The menu-bar icon turns **green** while a call sees your live webcam and **orange** while it sees your loop.
- Optional keyboard shortcut (in Settings) switches between Live and Loop from any app, with a brief on-screen confirmation, so it works even when a crowded menu bar hides the icon. Settings also has a Live/Loop switch.

## Build & install

Requires Xcode signed in to the team in `project.yml` (Camera Extensions need a paid developer team).

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project Afterimage.xcodeproj -scheme Afterimage -configuration Release -derivedDataPath build -allowProvisioningUpdates build
cp -R build/Build/Products/Release/Afterimage.app /Applications/
open /Applications/Afterimage.app
```

The first launch asks you to approve the camera in **System Settings → General → Login Items & Extensions → Camera Extensions**. Then choose **Afterimage** under Zoom → Settings → Video → Camera. If Zoom (or any video app) was already open, quit it completely and reopen it first: apps only look for cameras when they start.

Loops are stored in the app's sandbox container, under `~/Library/Containers/com.leohanon.Afterimage/`.

## Releasing

1. Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, and add a `## X` section to `CHANGELOG.md` (it becomes the release notes).
2. Merge to `main` and pull.
3. `scripts/release.sh` builds, signs with Developer ID, notarizes and staples, then packages `build/ship-<version>/Afterimage.dmg` and `.zip`. Check them, then run `scripts/release.sh --publish` to create the GitHub release, which the site's Download button serves.

It needs a one-time setup outside the repo, described at the top of the script: a Developer ID Application certificate in your keychain, a Developer ID provisioning profile for the app, an App Store Connect API key for notarizing, and Sparkle's update-signing key. Publishing uploads `appcast.xml` with the release, which is how installed copies learn about it.

**Back up the update-signing key.** Installed copies only accept updates signed with it, so if it's lost, every user has to reinstall by hand. Export it once with `build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account afterimage -x afterimage-sparkle-key.txt`, store it in a password manager, and delete the file.

For the Mac App Store, archive the `AfterimageAppStore` scheme instead.

## License

The code is released under the [MIT License](LICENSE). The Afterimage name and app icon are not covered by it: if you publish your own build, please give it a different name and icon.

