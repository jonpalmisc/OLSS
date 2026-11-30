# OLSS: Open Logic Stem Splitter

OLSS is a command-line tool that splits audio into stems using the stem-splitter models of Logic
Pro. It does the same processing as Logic, so the stems are almost the same as a Logic export.

OLSS does **not** include any models; it loads them from your Logic Pro installation.

## Requirements

- macOS 15 or later
- Logic Pro 13 (for `MAMLStemSplitter.framework`)
- Swift 5.9 or later

## Build

```sh
swift build -c release
```

The executable is `.build/release/olss`.

## Usage

```sh
olss song.wav                     # 6 stems
olss drums.wav --mode drums       # 6 drum stems
olss song.wav --mode combined     # 6 stems, then 6 drum stems from the drums stem
olss song.wav -o out --force      # write to ./out and replace existing files
```

Run `olss --help` for all options.

## FAQ

- **Is it AI slop?** Yes.
- **Is the code good?** No.
- **Does it work?** Yes.
- **Are you proud of this?** No.
