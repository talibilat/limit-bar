# LimitBar

LimitBar shows your AI coding limits in the Mac menu bar. Click the gauge to see how much of your Claude Code or Codex allowance you've used and when it resets. Each limit bar starts full and shrinks as you use the limit, so a full bar means 100% left. The gauge changes from green to yellow to red as the busiest tracked limit runs low.

LimitBar opens when you log in. The first run turns this on. To turn it off, open **Settings**, then **General**, and switch off **Open LimitBar when I log in**.

![LimitBar showing Claude Code session and weekly limits](docs/ss3.png)

## Install

[Download LimitBar for macOS](https://github.com/talibilat/limit-bar/releases/latest/download/LimitBar.dmg) from GitHub. LimitBar requires macOS 14 or later. The installer is for Apple silicon Macs.

1. Open `LimitBar.dmg` and drag **LimitBar** into **Applications**.
2. macOS blocks the app because it isn't signed with an Apple developer certificate yet. In Terminal, run `xattr -dr com.apple.quarantine /Applications/LimitBar.app`.
3. Open **LimitBar** from **Applications**, then click the gauge in the menu bar.

To upgrade, quit LimitBar first. Replace the old copy in **Applications**, then open the new one from there. Your settings and usage history are stored separately from the app. macOS may ask you to allow Keychain access again.

## Run It

Use these steps to connect your accounts. To try changes that aren't in a release yet, [build from source](#build-and-test).

### Claude Code

1. Sign in to Claude Code on this Mac. If you're already signed in, skip this step.
2. Open **Rate Limit** in LimitBar and click **Refresh**. If LimitBar finds no active login, it opens Claude Code's browser sign-in. You can close the menu while signing in.
3. If LimitBar shows **Connect**, click it and allow access when macOS asks. Signing in to Claude and letting LimitBar read that login are separate steps.

If limits still don't appear, run `claude auth status` in Terminal to check which login the CLI sees. A browser sign-in to claude.ai on its own doesn't sign in the CLI.

### Claude accounts in CLIProxyAPI

If you use [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI), LimitBar reads the Claude logins it saves in `~/.cli-proxy-api`. Each account appears under **Claude (CLI proxy)** with its own session and weekly limits. There is nothing to set up. LimitBar only reads those files and never changes them.

### Other providers

| Source | What LimitBar reads |
| --- | --- |
| Codex | Rate limits and usage from local session logs. Run a Codex session on this Mac, then open **Rate Limit**. |
| Anthropic API and OpenAI API | Usage and spend from your organization. Add the provider in **Settings**, then refresh it there. An Admin API key gives access to billing reports. |
| Azure OpenAI | You can configure a resource endpoint and API key. Token totals can come from local usage events. The API key alone doesn't give LimitBar subscription quota or billing totals. |
| Custom tools | Usage events from a file you choose. The file must use the [custom source format](docs/CollectorSchemaV1.md). |

## Usage and history

**Usage** shows tokens and costs for today or the current week. **History** shows daily totals and marks gaps separately from days with zero usage. If you enter prices in Settings, LimitBar labels the costs it calculates as estimates. **Analysis** shows forecasts when enough measurements are available.

## Privacy

LimitBar has no account, cloud sync, or telemetry. It stores settings and usage totals on your Mac and keeps API keys in macOS Keychain. It doesn't store prompts, code, responses, or raw provider replies in its usage database. Reading Claude limits and refreshing an API provider send requests to that provider.

## Build and test

You need Git and Xcode 16 or later.

```sh
git clone https://github.com/talibilat/limit-bar.git
cd limit-bar
open LimitBar.xcodeproj
```

In Xcode, choose the **LimitBar** scheme and **My Mac**, then press **Command-R**. Quit any installed copy first so you can tell which build is running.

From the repository folder, run:

```sh
swift test --package-path LimitBarCore
scripts/validate-migrations.sh
xcodebuild test -project LimitBar.xcodeproj -scheme LimitBar -destination 'platform=macOS' -only-testing:LimitBarTests CODE_SIGN_IDENTITY=-
```

See [QA](docs/QA.md) for UI tests, [data recovery](docs/MIGRATIONS_AND_RECOVERY.md) if a database won't open, and [releasing](docs/RELEASING.md) for signing and publishing installers.
