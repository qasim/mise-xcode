# mise-xcode

> Xcode plugin for [mise](https://github.com/jdx/mise).

Declare the Xcode version a project uses in `mise.toml`. While you work in the project, mise [installs that version](#installing-xcode) when needed and sets `DEVELOPER_DIR`, so `xcodebuild`, `xcrun`, `swift` and Apple's other command-line tools use it.

## Setup

Add the plugin and the Xcode version your project uses to its `mise.toml`:

```toml
[plugins]
xcode = "qasim/mise-xcode"

[tools]
xcode = "26.2.0"
```

Then run:

```bash
mise install
```

If your Mac doesn't have the selected Xcode yet, the plugin downloads it with [xcodes](https://github.com/XcodesOrg/xcodes) and sets it up.

## Usage

Inside your project, Apple's tools use the selected Xcode, if mise is [activated](https://mise.jdx.dev/getting-started.html#activate-mise) in your shell:

```bash
xcodebuild -version  # Xcode 26.2
```

Otherwise, run commands with `mise exec`:

```bash
mise exec -- xcodebuild -version
```

Tools that run through mise's shims, such as tuist installed with mise, also use the selected Xcode.

## Choosing a version

A version can be written in any of these ways:

| Version | Selects |
| --- | --- |
| `latest` | The latest stable Xcode |
| `26` | The latest stable Xcode 26 |
| `26.2.0` | Xcode 26.2.0 |
| `27.3.0-beta.2` | A pre-release. Run `mise ls-remote --prerelease xcode` to see them all. |

`mise use` takes them too, such as `mise use xcode@latest`.

### Using an .xcode-version file

The plugin can read the `.xcode-version` file that xcodes and fastlane use. Turn this on in `mise.toml`:

```toml
[settings]
idiomatic_version_file_enable_tools = ["xcode"]
```

The file holds one version, written as xcodes reads it, such as `26.0` or `14.0b6`, or as Apple writes it, such as `14.0 Beta 6`. As with xcodes, the version is exact: `26` means Xcode 26.0.0, not the newest Xcode 26. A version in `mise.toml` takes precedence over the file.

## Installing Xcode

If the Xcode you select is already installed, the plugin uses it. If not, the plugin downloads it with [xcodes](https://github.com/XcodesOrg/xcodes) and sets it up, which may need your administrator password.

Add xcodes to your tools too, so mise installs it alongside Xcode:

```toml
[tools]
xcode = "26.2.0"
xcodes = "latest"
```

Without it, the plugin uses the xcodes on your PATH, or has mise install the latest one.

### Finding Xcode

By default, the plugin looks for Xcode anywhere on your disk. To look in one folder only, set `search_path`:

```toml
[tools]
xcode = { version = "26.2.0", search_path = "/Applications" }
```

To use an Xcode the plugin can't find, such as one on a volume Spotlight doesn't index, link it with mise:

```bash
mise link xcode@26.2.0 /Volumes/Tools/Xcode-26.2.app
```

### Signing in

The first time, xcodes asks for your Apple ID and a two-factor code in your terminal, then remembers the session for a while. When `mise install` can't ask, such as in CI or when an agent runs it, sign in beforehand by running `mise install` yourself in a terminal, or set `FASTLANE_SESSION` to a session from `fastlane spaceauth`.

### Options

```toml
[tools]
xcode = {
  version = "26.2.0",
  platforms = ["iOS", "watchOS"],
  components = ["metalToolchain"],
  install_dir = "~/Applications",
}
```

- `platforms`: simulators to download, such as `iOS`, or `iOS@26.0` for an older one.
- `components`: components to install: `metalToolchain`, or `deviceSupport` for Apple's updates that add newer devices to this Xcode, which may need your administrator password.
- `install_dir`: where Xcode is installed. Defaults to `/Applications`, or `search_path` if you set one.
- `install = false`: only select an Xcode that's already installed.

If you add platforms or components later, run `mise install` to install them.

## Troubleshooting

### ```Could not find Xcode <version> (<build>) within the search path `<search path>`.```

The plugin was not able to find a valid Xcode installation for the provided version.

Make sure you have it installed and it's available inside the search path. By default, this plugin looks for Xcode installations with a search path of `/`, i.e. anywhere on your disk. To have the plugin install it, see [Installing Xcode](#installing-xcode).

The plugin links each mise installation to the selected Xcode's `Contents/Developer` directory. If you move or rename the Xcode application after selecting it, run `mise install` to refresh the link.

### ```No Xcode release matches version <version>.```

According to the plugin, this Xcode version doesn't exist at all.

Double check that the Xcode version you're trying to use is listed in [qasim/Xcode](https://github.com/qasim/Xcode/blob/main/releases.json).

### ```Failed to download Xcode <version> (<build>): `xcodes` needs to sign in to your Apple ID.```

See [Signing in](#signing-in), and make sure xcodes is up to date.

### ```Failed to download Xcode <version> (<build>) with `xcodes`.```

In the output of `mise install`, the lines from xcodes just before this error should say what went wrong. An out-of-date xcodes is a common cause, so updating it may help.
