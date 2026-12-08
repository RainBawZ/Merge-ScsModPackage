# Merge-ScsModPackage

`Merge-ScsModPackage.ps1` merges source directories and/or SCS mod packages into a common directory, adds the configured metadata files (e.g. `manifest.sii`, `thumb.jpg`, `desc.txt`), optionally invokes [Optimize-ModPackage (Standalone utility)](https://github.com/RainBawZ/Optimize-ModPackage), before finally packing the common directory into a `.scs` HashFS v2 mod package.

## Requirements

- PowerShell 7.2 and .NET 6 or later.
- The extractor and both SCS packer executables configured in `settings.ini` (See **Companion executables** below).
- [Optimize-ModPackage](https://github.com/RainBawZ/Optimize-ModPackage) (if enabling `[Optimization]` section).
- Source directories or packages, plus an existing metadata directory.

### Companion executables

The three companion executables are **not included** in this repository and must be downloaded manually using the URLs further below, or through the included `Get-Executables`-script:
```powershell
pwsh -File .\Get-Executables.ps1
```

If downloading manually, save them in this folder using the configured filenames, or update their paths in `settings.ini`.

- ### `extractor.exe` - [**Extractor** by **sk-zk**](https://github.com/sk-zk/Extractor).
- ### `scs_packer_new.exe` - [**SCS Packer v1.55** (latest)](https://download.eurotrucksimulator2.com/scs_packer_1_55.zip).
- ### `scs_packer_old.exe` - [**SCS Packer v1.50** (Older, less "strict" version, retained as a fallback)](https://download.eurotrucksimulator2.com/scs_packer_1_50.zip).

The newer SCS Packer enforces stricter file-metadata requirements. If it cannot package the merged files, the script retries with the older packer, which may accept files the newer version rejects.

## Usage

Run the script from PowerShell:

```powershell
pwsh -File .\Merge-ScsModPackage.ps1
```

\- Or dot-source it within an existing session:

```powershell
. .\Merge-ScsModPackage.ps1
```

The script prints progress and errors to the console. With logging enabled, it writes a fresh timestamped log to `LogFile`.

Reparse points (such as symbolic links) encountered while traversing sources or metadata are skipped. The output, metadata, and source directories must not overlap.

The script reads `settings.ini` from its own folder. If the file is missing, it creates a starter configuration and exits; edit the file and run the script again.

## **Important**

**The configured output directory is emptied recursively at the start of every run.** Do not point it at a folder **containing files you want to keep**. If a **package source** is configured, its **extraction folder** beside the script is **also cleared before extraction**.

## Configuration

Paths may be absolute or relative. Relative paths for source entries, output and metadata directories, tools, and the log file are resolved relative to the script folder.

```ini
[MergeOrder]
1=path/to/directory
2=./relative/path/to/directory

[General]
OutputDirectory=./output_directory
MetaDirectory=./meta
PackAfterMerge=true

[Tools]
; All three paths are mandatory.
Extractor=./extractor.exe
PackerOld=./scs_packer_old.exe
PackerNew=./scs_packer_new.exe

[Logging]
Enable=true
LogFile=./merge.log

[OptimizeModPackage]
Enable=false
Path=./Optimize-ModPackage.ps1
```

Required settings are:

- `[MergeOrder]`: At least one ordered entry. Keys must be unique non-negative integers (the script accepts values up to 65535); entries are processed numerically, not by their textual order in the file. Values can be directories or `.scs` packages. If a directory does not exist, the script also checks for a package at that path with `.scs` appended.
- `[General]`: `OutputDirectory`, `MetaDirectory` and `PackAfterMerge`. The metadata directory must already exist; the output directory is created if needed. `PackAfterMerge` must be `true`, `false`, `1`, or `0`.
- `[Tools]`: `Extractor`, `PackerOld`, and `PackerNew`; all three files must exist.

Optional settings are:

- `[Logging]`: If section is present, `Enable` must be `true`, `false`, `1`, or `0`, and `LogFile` must be set. When logging is enabled, each run replaces the previous log.
- `[OptimizeModPackage]`: If section is present, `Enable` must be `true`, `false`, `1`, or `0`, and `Path` must be set. The script overrides `Enable` and forces `false` if `Path` does not exist. If `Enable` parses as `$True` and `Path` exists, the script dot-sources `Path` to import the function, then executes `Optimize-ModPackage -ScrubComments` on the output-directory path.

The INI parser accepts blank lines and lines beginning with `;` or `#` as comments. Sections and keys must not be duplicated, and keys must appear after a section header.

## Merge behavior

1. The script validates the configuration and source paths, then clears the output directory before copying anything into it.
2. Sources are processed in ascending merge-order index. Directories are copied as-is. `.scs` packages are extracted to a directory named after the package beside the script; an existing extraction directory is cleared first. ZIP-format packages use the configured extractor, while SCS-format packages use the new packer.
3. Source files are copied with later sources overwriting earlier files at the same relative path. Source `.jpg` and `.txt` files and files named `manifest.sii` are skipped as metadata.
4. The contents of `MetaDirectory` are copied last, so metadata files can overwrite files from any source.
5. The optimization step runs, then the merged directory is packed to a sibling file named `<OutputDirectory>.scs`. The new packer is tried first; the old packer is used if packing fails.
