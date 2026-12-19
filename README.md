# Puzzle-Dragon-iosmod

AUTOCAT JP iOS MOD for Puzzle & Dragons.

- Features: one-hit (toggle, on by default), invincibility (toggle,
  off by default), speed (numeric input, 1.0 by default; committed
  from the keyboard Done button or by closing the menu)
- UI: rainbow menu icon (draggable), black/gold drawer, app-exit button
- Patch: direct Mach-O patch, same shape as the other AUTOCAT JP mods.
  The HP subtraction branches to a cave stub that reads a config byte
  in a `__DATA,__padcfg` section; the framework UI writes that byte.
  Runtime code patching is blocked by code signing on stock iOS.
- Core: Rust (`no_std`, no external crates) — signature verification
  before enabling. Signature data is stored encoded; the key is split
  between the Rust core and the Objective-C side.
- UI/entry: Objective-C++ (`objc/PadMod.mm`)

## Build

```sh
rustup target add aarch64-apple-ios
IOS_SDK=/path/to/iPhoneOS.sdk ./build.sh
python3 tools/inject.py <decrypted.ipa> [out.ipa]
```

The output IPA is unsigned. Sign it with ESign before installing.
`tools/inject.py` applies the patch, adds the `__padcfg` section and a
load command for `PadMod.framework`, and copies the framework in.
