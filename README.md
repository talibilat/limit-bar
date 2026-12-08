# LimitBar

LimitBar shows your AI coding limits in the Mac menu bar. Click the gauge to see how much of your Claude Code, Codex, Cursor and Antigravity allowance is left and when it resets.

**[Website](https://talibilat.github.io/limit-bar/)** · **[Download](https://github.com/talibilat/limit-bar/releases/latest/download/LimitBar.dmg)** · [Releases](https://github.com/talibilat/limit-bar/releases)

<p align="center"><img src="docs/screenshot.png" alt="LimitBar showing session and weekly limits as bars that shrink as you use them" width="440"></p>

Each bar starts full at 100% left and shrinks as you use the limit. The gauge turns from green to yellow to red as your busiest limit runs low. LimitBar opens when you log in, and you can turn that off in **Settings**, then **General**.

## Install

LimitBar needs an Apple silicon Mac with macOS 14 or later.

1. Open `LimitBar.dmg` and drag **LimitBar** into **Applications**.
2. macOS blocks the app because it isn't signed with an Apple developer certificate yet. In Terminal, run `xattr -dr com.apple.quarantine /Applications/LimitBar.app`.
3. Open **LimitBar** and click the gauge in the menu bar.

To upgrade, quit LimitBar and replace the old copy in **Applications**. Your settings and history are kept.

## Connect your accounts

- **Claude Code.** Sign in to Claude Code on this Mac, open **Rate Limit** and click **Refresh**. If LimitBar shows **Connect**, click it and allow access when macOS asks. If limits don't appear, run `claude auth status` to check which login the CLI sees.
- **Claude accounts in [CLIProxyAPI](https://github.com/router-for-me/CLIProxyAPI).** LimitBar reads the logins saved in `~/.cli-proxy-api` and shows each account on its own. There is nothing to set up.
- **Codex.** Run a Codex session on this Mac. LimitBar reads its local session logs.
- **Anthropic API, OpenAI API, Azure OpenAI and custom tools.** Add them in **Settings**. See the [custom source format](docs/CollectorSchemaV1.md).

**Usage** shows tokens and cost for today or this week, **History** shows daily totals, and **Analysis** shows forecasts when there is enough data.

## Privacy

No account, cloud sync or telemetry. Settings and usage totals stay on your Mac, and API keys live in macOS Keychain. LimitBar never stores prompts, code or responses. Reading Claude limits or refreshing an API provider sends a request to that provider.

## Build

You need Git and Xcode 16 or later.

```sh
git clone https://github.com/talibilat/limit-bar.git
cd limit-bar
scripts/install-local.sh        # build and install to /Applications
swift test --package-path LimitBarCore
```

More in [QA](docs/QA.md), [data recovery](docs/MIGRATIONS_AND_RECOVERY.md) and [releasing](docs/RELEASING.md).
