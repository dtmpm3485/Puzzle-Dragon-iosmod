# Puzzle-Dragon-iosmod

AUTOCAT JP iOS MOD for Puzzle & Dragons.

- Feature: one-hit (toggle in the menu)
- UI: right-edge tab, black/gold drawer, app-exit button
- Core: Rust (`no_std`, no external crates) — signature scan and the
  in-memory patch. Signature/patch data is stored encoded; the key is
  split between the Rust core and the Objective-C side.
- UI/entry: Objective-C++ (`objc/PadMod.mm`)

## Build

```sh
rustup target add aarch64-apple-ios
IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh
python3 tools/inject.py <decrypted.ipa> [out.ipa]
```

The output IPA is unsigned. Sign it with ESign before installing.
The game binary itself is not modified; only a load command for
`PadMod.framework` is added.
