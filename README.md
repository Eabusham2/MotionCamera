# Motion Camera

A small iPhone/iPad app that watches a camera for sustained movement and automatically records silent video clips. Motion detection uses ordinary pixel comparisons. There are no AI models, person/object classifiers, cloud services, or separate motion sensors.

## Use it

1. Download **MotionCamera-unsigned.ipa** from [Releases](https://github.com/Eabusham2/MotionCamera/releases/latest), sign it with your own Apple identity using a compatible sideloading tool, and install it. An unsigned IPA cannot be opened and installed directly by iOS.
2. Allow camera access, choose a camera, place the device somewhere steady, and tap **Arm**.
3. Sustained motion starts a clip. Recording continues until the configured quiet period has passed. Open **Clips** to play, share, delete, or save clips to Photos.
4. Adjust sensitivity, minimum moving area, and confirmation time for your scene. Switching off automatic recording leaves visual motion monitoring enabled.

Requires iOS/iPadOS **17 or later**. Keep the app open; locking the device, leaving the app, or an interruption stops monitoring. Monitoring keeps the screen awake. Videos are silent; the app never requests microphone access. Clips remain on the device unless you choose to share or export them.

Completed clips are also available in **Files → On My iPhone/iPad → Motion Camera → Clips**, and through Finder file sharing.

## Cameras

The camera menu lists built-in and connected external cameras exposed through Apple's AVFoundation API. Built-in wide, ultrawide, telephoto, and front cameras appear when the device has them. Only one camera is monitored at a time.

Apple documents USB Video Class (UVC) camera support on **USB-C iPads**. This does not make arbitrary USB webcams available on iPhone. An external camera must be supported and exposed by the operating system. Proprietary camera accessories, RTSP, MJPEG and network/IP cameras are not implemented.

- [Apple: External camera device type](https://developer.apple.com/documentation/avfoundation/avcapturedevice/devicetype-swift.struct/external)
- [Apple: Support external cameras in your iPadOS app](https://developer.apple.com/videos/play/wwdc2023/10106/)

## How motion filtering works

The app analyzes a small grayscale copy of the camera frames. Spatial averaging and a measured noise threshold suppress grain. Brightness compensation handles broad exposure changes. A minimum connected region and a confirmation interval reject isolated hot pixels and one-frame changes. Large scene changes reset monitoring briefly so camera movement and exposure transitions can settle.

No filter can guarantee zero false triggers under every lighting condition. Moving shadows, screens, foliage, flashing lights, vibrations, and severe low-light noise can still look like motion. Filtering may miss very small, faint, fast, or full-frame movement. Use a steady camera and tune the controls for the scene. The operating system still performs its normal camera image processing; the app adds no AI recognition or generated imagery.

## Build

Open `MotionCamera.xcodeproj` with **Xcode 16.4 or later**. The project automatically includes Swift files inside `MotionCamera/`; no package manager or project generator is required. Choose your signing team to run on a physical device.

For the same unsigned package produced by CI, run on macOS with Xcode selected:

```sh
bash scripts/build-unsigned.sh
```

The script runs the focused deterministic motion checks and a synthetic-frame video recording/playback check, compiles the actual Release app for arm64 iOS, and verifies the unsigned bundle and IPA. Outputs are `dist/MotionCamera-unsigned.ipa` and `dist/SHA256SUMS.txt`.

The single GitHub Actions workflow builds on `main` pushes, version tags, and manual runs. A `vMAJOR.MINOR.PATCH` tag publishes a normal release after all checks pass. A manual run can also publish the tested commit by providing a release tag. Build numbers use the workflow run number. No Apple signing secrets are needed.

Compilation and synthetic motion tests do not verify camera hardware, real scenes, USB accessories, installation signing, or sustained recording on a physical device.
