# Escriba

Escriba is an open-source macOS menu bar app that turns speech into text on your Mac, with nothing sent to the cloud. It transcribes recordings, transcribes meetings live, and dictates into any text field.

It requires macOS 26 and Apple Silicon. M3 and later are officially supported. On older chips Escriba warns you and offers a "Try Anyway" option.

Escriba is in early development. The current build is the app skeleton: a menu bar item, an empty Library window, the chip check, and a first-launch setup that asks for Microphone, System Audio Recording, and Accessibility access.

## Build

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The Xcode project is generated from `project.yml` and is not checked in.

```sh
brew install xcodegen
xcodegen
open Escriba.xcodeproj
```

To build from the command line:

```sh
xcodebuild -scheme Escriba -destination 'platform=macOS' build
```

The app is signed ad hoc ("Sign to Run Locally"), so no Apple developer account is needed.

All logic lives in the `EscribaCore` Swift package. Run its tests with:

```sh
cd Packages/EscribaCore
swift test
```

## Attribution

Escriba transcribes with **Cohere Transcribe 2.0 Nano** by [Cohere Labs](https://cohere.com/research), licensed under the Apache License 2.0. The model weights are Cohere's and are not covered by Escriba's MIT license. The bundle Escriba downloads was converted from Cohere's checkpoint for use with cohere-metal.

The transcription engine is [cohere-metal](https://github.com/BradleyFarquharson/cohere-metal) by Bradley Farquharson, licensed under the MIT License.

## License

Escriba's source code is released under the [MIT License](LICENSE).
