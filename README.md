<img src="docs/icon.png" width="96" align="right" alt="">

# RarOpener

Open `.rar` files on a Mac the same way you open `.zip`: double-click, and a folder appears next to the archive.

```sh
brew install bohdan-dev222/tap/rar-opener && rar-opener register
```

That is all. `rar-opener register` tells Finder about the app and is needed only once, not after upgrades. On macOS 14 and older Homebrew builds the app from source, which needs up-to-date Xcode Command Line Tools.

## What it does

- Unpacks into a new folder next to the archive. If the archive holds a single folder, you get that folder. Nothing is ever overwritten: the next copy is called `Name 2`.
- Asks for the password if there is one.
- Handles multi-part archives (`.part1.rar`, `.part2.rar`…): open any part.
- Shows a progress bar with a Cancel button for big archives, and no window at all for small ones.
- Leaves nothing half-unpacked if something goes wrong.
- Keeps the "downloaded from the internet" mark on unpacked files, so macOS still checks the apps inside.

It only unpacks. Creating `.rar` files is not supported.

English, Russian and Ukrainian. macOS 12 or later, Apple silicon and Intel.

## If double-click opens another app

Run `open "$(brew --prefix)/var/rar-opener/RarOpener.app"` and it will offer to become the default app for `.rar`.

The first time you unpack something in Downloads, Desktop or Documents, macOS asks whether RarOpener may access that folder.

## Uninstall

```sh
brew uninstall rar-opener && rm -rf "$(brew --prefix)/var/rar-opener"
```

## Command line

```sh
rar-opener extract archive.rar
echo "password" | rar-opener extract --password-stdin archive.rar
```

## Development

`make` builds `build/RarOpener.app`, `make test` runs the tests.

## License

MIT, except `vendor/unrar`: the unmodified [UnRAR](https://www.rarlab.com/rar_add.htm) 7.3.3 source by Alexander Roshal, under [its own license](vendor/unrar/license.txt). It may be used in any software to handle RAR archives free of charge, but not to develop a RAR-compatible archiver or to re-create the RAR compression algorithm.

Not affiliated with RARLAB or WinRAR.
