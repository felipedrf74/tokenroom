# Privacy

Last updated: December 24, 2026. Questions: [open an issue](https://github.com/felipedrf74/tokenroom/issues).

Tokenroom runs on your Mac, iPhone, and Apple Watch. There is no Tokenroom account and no Tokenroom server. Syncing between your devices goes through your own iCloud account.

## What Tokenroom reads

Only for the providers you turn on.

### Logins other tools already keep on your Mac

| Provider | What Tokenroom reads | Where it reads usage |
|---|---|---|
| Grok Build | `~/.grok/auth.json` after `grok login` | `cli-chat-proxy.grok.com` |
| Grok Bot | The active account’s access token in `~/Library/Application Support/Grok Bot/sand-secrets.json`, opened with Grok Bot’s own Keychain item `Grok Bot Safe Storage`. Cursor’s access token (below) only when that file isn’t there. | `api2.cursor.sh` |
| Claude | Keychain items `Claude Code-credentials…` after `claude login`, or the Claude Code status line if you turn on the bridge | `api.anthropic.com` |
| OpenAI (Codex) | `~/.codex/auth.json` after `codex login`, and the last rate limits in the newest session files in `~/.codex/sessions` (below) | `chatgpt.com` |
| Cursor | Keychain item `cursor-access-token` first, then Cursor’s `state.vscdb` (also when the Keychain’s token has expired or is refused) | `api2.cursor.sh` |
| GitHub Copilot | `~/.config/github-copilot/apps.json` or `hosts.json`, or the gh CLI’s login (`~/.config/gh/hosts.yml` and its Keychain item `gh:github.com`). When those are missing or refused, a fine-grained token you add (below). | `api.github.com` |
| Antigravity | Runs `agy -p /usage` (agy 1.1.11 or later), which reads its own login. Tokenroom only checks that the Keychain item `gemini` exists; it never reads the token. | through agy |
| Devin | `~/.local/share/devin/credentials.toml`, or the Devin or Windsurf app’s `state.vscdb` | `server.codeium.com` |
| Z.ai, MiniMax | The key in `~/.claude/settings.json` when Claude Code is pointed at them | `api.z.ai` or `open.bigmodel.cn`; `api.minimax.io` or `api.minimaxi.com` |
| Kimi Code | `~/.kimi-code/credentials/kimi-code.json` while its access token is valid, or the key in `~/.claude/settings.json` | `api.kimi.com` or `api.kimi.ai` |
| OpenCode Go | `~/.local/share/opencode/auth.json` | `opencode.ai` |

Those files and Keychain items stay where their tools put them. Tokenroom reads them in place. For Claude, Grok Build, and Codex, when an access token is about to expire, Tokenroom exchanges that tool's refresh token and writes the new access and refresh tokens back into the same login, so the tool stays signed in. The exchange goes to that tool's own token host: `platform.claude.com`, then `console.anthropic.com`, for Claude; `auth.x.ai` for Grok Build; `auth.openai.com` for Codex. `console.anthropic.com` is asked only when `platform.claude.com` can't be reached. The new tokens sit in Tokenroom's own Keychain only until that write succeeds, then they are removed. They are not copied anywhere else and are not synced. Every other login is read only. Tokenroom also checks when those files last changed, to notice a new sign-in. When Cursor's or Devin's database is locked, Tokenroom reads a temporary copy and deletes it right away. If a refresh token is no longer accepted, that provider's card asks you to sign in to the tool. Most of these providers are read from the same endpoints their own apps use, which aren't public APIs and can change; Z.ai, MiniMax, Kimi Code, and OpenCode Go are read as described under Keys you add.

Codex writes its rate limits into its session files while it works. Tokenroom reads the start and the end of the newest ones, in memory, to find those limits and check that the session belongs to the account signed in to Codex. Those files also hold your conversations; Tokenroom keeps only the limits and stores or sends nothing else from them.

If you turn on the Claude Code status-line bridge, Tokenroom also reads `~/.claude.json` for the list of your Claude Code projects, and each project's `.claude/settings.json` and `.claude/settings.local.json`, only to tell you which projects set their own status line. It never changes project settings.

### Keys you add

For pay-as-you-go and organization providers (OpenRouter, DeepSeek, Moonshot, Vercel AI Gateway, OpenAI, Anthropic, and xAI organization billing), optionally for coding plans, and for GitHub Copilot through GitHub's billing API, you paste an API key or token in Settings. Tokenroom:

- keeps it in this device’s Keychain only, never synced to iCloud or sent to your other devices. Signed Mac builds use the data-protection keychain and copy keys saved by an earlier build there. The existing legacy copy stays until you remove the key; Tokenroom reports an error if either location could not be cleared. A failed replacement keeps your previous key.
- shows only its last four characters
- uses it only to read usage, balance, or cost (`openrouter.ai`, `api.deepseek.com`, `api.moonshot.ai` or `.cn`, `ai-gateway.vercel.sh`, `api.openai.com`, `api.anthropic.com`, `management-api.x.ai`, `api.github.com`, and the coding-plan hosts above)

OpenRouter, DeepSeek, Moonshot, Vercel AI Gateway, OpenAI, Anthropic, xAI, GitHub, and MiniMax's Token Plan are read through APIs the provider documents. Z.ai, Kimi Code, OpenCode Go, and MiniMax's older Coding Plan are read from usage endpoints the provider hasn't documented (Z.ai's usage plugin and the Kimi Code CLI call the same ones), so they can change without notice.

For Copilot, the token needs only the "Plan" (read) permission. Tokenroom reads your GitHub username with it, to ask for that account's AI credit usage this month, and keeps neither. The plan you pick next to the token stays with it on the device.

Admin and management keys can change an organization. Create a dedicated key you can revoke. When an xAI key can also change keys or billing, Tokenroom says so before saving it.

## What Tokenroom stores

In `~/Library/Application Support/Tokenroom/`:

- `snapshots.json`: each provider’s used percent, reset times, window names, plan name, amounts the provider reports (a balance, spend, credits left, or banked resets), an organization's spend for each day of this month, and what used a reading when the provider says so (by model, product, tool, period or kind of balance). Only names Tokenroom knows to be public are kept there; any other is saved as "Other"
- `checked.json`: when each provider last answered
- `history.json`: a week of hourly used percents, and for balances the amount left each hour, plus when windows reset, for pace, forecasts, and sparklines
- `alerts.json`: the last reading of each provider, the IDs of alerts already sent and the highest level each window's alerts reached, and the full text of alerts waiting for quiet hours to end, so each alert goes out once
- `news.json`, only if you turn on News: public model names and prices; story titles, publisher dates, bounded excerpts, links and identities; provider status updates observed by this device; source check times and failures
- `News/news-library.json`: saved public story/model/skill metadata, including publisher or skill-owner names, bounded excerpts, original links, saved dates, and device-local read identities and dates. Saved skill rankings include their source and check date. This library is separate from usage readings and never enters iCloud, the App Group, or the Watch
- `News/skills.json`: the last copy of each public skill list you opened, with when it was checked
- `bridge/`, created when you turn on the Claude Code status-line bridge: the bridge script, the last rate limits Claude Code reported, and your previous status line, so turning the bridge off restores it. The bridge changes only `statusLine` in `~/.claude/settings.json`, leaves the rest of the file as you wrote it, and keeps no copy of it. It doesn't edit a `settings.json` that links elsewhere (dotfiles other Macs may share), or one it can't write; Settings tells you what to change instead. Turning the bridge off removes these files. (Tokenroom 2.0.0 kept copies of the file here; 2.0.1 deletes them when it starts. If yours was a link that 2.0.0 replaced with a file, the copy of the link, which holds only where it pointed, stays until you dismiss Settings' note about it or turn the bridge off.)

In `UserDefaults` for this app: enabled providers, which providers this install has seen, menu bar choices, the popover's style, the X Subscription choice, refresh interval, any wait Codex or Grok Build asked for (its time, and a one-way digest of the login file's size, dates and file number, never its contents), budget/reference amounts with their saved currency, alert choices (and the copy of them last shared through iCloud), the time zone this Mac last gave quiet hours, when old alert records were last deleted, whether an iPhone has ever asked this Mac for live readings (yes or no), and News choices.

On first launch after the rename from Headroom, Tokenroom copies Headroom’s settings and `snapshots.json` from `app.headroom.mac` and `~/Library/Application Support/Headroom/`.

## iPhone and Apple Watch

When iPhone sync is on, the signed Mac app writes the same readings as `snapshots.json`, plus the hourly history (including the currency and last check time of balance samples), to a private database in your iCloud account. Only your devices signed in to that account can read it. Turning iPhone sync off stops new writes; one already on its way when you turn it off may still finish.

On iPhone, Tokenroom keeps:

- the latest readings and a week of history in its App Group container, so its widgets can show them, plus readings the widgets took for that history (one per provider an hour, for up to a week), when each key provider was last called and any wait it asked for, and when each widget refreshed in the last two days (by size, style, and the provider it leads with)
- which providers its widgets show and in what order, in its App Group settings (provider names only); it never leaves the iPhone
- a sync health note in its App Group settings: for reading iCloud, handing readings to the Watch, and background refreshes, when each last ran, a one-word result (such as `ok`, `failed`, or `notPaired`), and when it last went well. Dates and those words only; it never leaves the iPhone
- when it last checked its iCloud subscriptions, and which kinds of Tokenroom records it has seen in iCloud (yes or no, and the oldest and newest creation dates)
- which plans signed in to on the iPhone it's leaving to your Mac for now, because the Mac read them within the last 15 minutes or so (provider names only)
- its alert ledger, like the Mac's `alerts.json` (the last reading of each provider it reads with a key or a sign-in, alert IDs sent, and the text of alerts waiting for quiet hours), alerts it showed before it could tell iCloud, the alert choices as last shared, and the time zone it last gave them
- API keys you add there in the iPhone’s Keychain, readable only by Tokenroom and its widgets, never synced
- the device-local public News cache and follow choices in its App Group container; saved/read library metadata remains in the app’s own Application Support storage, outside the App Group and usage relay. Saved items can be read offline, while opening their original pages requires a connection
- plan sign-ins you add there (below) in the iPhone’s Keychain, in Tokenroom’s own item that only the iPhone app can read (not its widgets, the Watch, or your other devices), never synced

### Plans you sign in to on the iPhone

Codex (your ChatGPT plan), Grok Build, Cursor, and Grok Bot can be signed in to on the iPhone itself, under **Settings → Plans**, without a Mac. You sign in on the company’s own page: OpenAI’s and xAI’s by approving a short code Tokenroom shows, and Cursor’s in Safari, where a Grok or X account works too. Grok Bot runs on your Cursor account, so one Cursor sign-in reads both. Tokenroom never sees your password. What comes back is a sign-in of Tokenroom’s own on that iPhone, not a copy of a login from your Mac or another tool. Tokenroom keeps:

- the access token, the refresh token, when the access token expires, and which token host and public client issued them. It drops everything else the company sends with them: email, name, account, organization, and ID tokens. Codex’s workspace and Grok’s user, which their usage endpoints ask for, are read from the access token each time it’s sent and aren’t stored.
- when you signed in, and whether the sign-in is ready, being renewed, or was refused.

It uses that sign-in only to read the plan’s usage, from the same endpoints the Mac reads through each tool’s login (`chatgpt.com`, `cli-chat-proxy.grok.com`, `api2.cursor.sh`), and renews it before it expires at the company’s token host (`auth.openai.com`, `auth.x.ai`, `api2.cursor.sh`). Grok Build’s sign-in asks for the Build proxy and a refresh token (plus `openid`, whose ID token Tokenroom drops). The sign-ins use each company’s own public client, the one its command-line tool or app uses, because none of these companies offers one for other apps. Those endpoints and sign-ins aren’t documented for other apps and can change or stop working without notice. Cursor’s sign-in also sends back an account ID, which Tokenroom drops. If a renewal gets an unclear answer, Tokenroom asks you to sign in again rather than send the same refresh token twice. A token host that says it's busy (HTTP 429 or 503) issued nothing, so the sign-in stays and is renewed a little later. While your Mac reads the same plan, the iPhone leaves its own reading of it to the Mac, and reads it again when the Mac stops or you pull to refresh. **Sign Out on This iPhone** deletes the sign-in (Cursor’s and Grok Bot’s together); it doesn’t sign you out anywhere else.

Claude can’t be signed in to on the iPhone. Anthropic’s terms (code.claude.com/docs/en/legal-and-compliance) don’t allow other apps to offer a Claude.ai login or to keep its tokens, so from November 7, 2026 a Claude reading on the iPhone comes only from Tokenroom for Mac. If an earlier version of the iPhone app kept a Claude sign-in, the app deletes it from the iPhone’s Keychain the first time it opens after the update (once the iPhone has been unlocked), without contacting Anthropic.

Claude, Antigravity, and Devin are read only by Tokenroom for Mac, from the login on that Mac. A login on your Mac stays on your Mac.

When you add keys or sign in to plans on the iPhone, it writes its own readings (never the keys or sign-ins) to the same iCloud database, so your other devices can show them. **Settings → Sync and devices → Delete Tokenroom data from iCloud** removes every Tokenroom record there, from all your devices. A Mac with iPhone sync on writes its readings and history again within the hour, and alert choices you changed within half an hour; turn sync off on that Mac first to keep them out.

The records carry readings only: used percents, reset times, window names, plan names, amounts (and whether a limit is a budget you set), an organization's spend for each day of this month, what used a reading (public names only, otherwise "Other"), a provider's category, and the Mac's pace forecast for each window. They never contain tokens, API keys, email addresses, names, account or organization IDs, or file paths.

Alerts travel the same way. When a window crosses 80% or 95%, resets after heavy use, a banked reset arrives or is about to expire, or a balance or budget runs low, a Mac saves a short alert record (provider, kind, level, and the text you see) that your iPhone shows as a notification. Your alert choices and quiet hours, with the time zone quiet hours keep (your iPhone gives it its own zone when that zone changes or you change a choice there; a Mac gives it its own only when the Mac's zone changes, so every device holds alerts for the same night), are one more record, which the iPhone and your Macs both read and update, so a change on either applies to both. Your iPhone, and Macs while iPhone sync is on, delete alert records older than two weeks. Updated collectors also keep private delivery ownership metadata: provider/window and alert key, an immutable reset time, canonical alert ID, pushed/shown mode and retention time. This prevents duplicate reset-window alerts between updated devices; active future windows keep ownership beyond the alert record's two-week lifetime. This metadata contains usage identity only, never credentials or News choices. Older app versions do not participate in that coordination.

On Apple Watch, Tokenroom reads the same iCloud records and keeps the latest readings on the Watch, for its app and complications, and when its complications last refreshed. When the iPhone is near, it also hands the Watch its latest readings directly (WatchConnectivity), sooner than iCloud would, and whether the iPhone can show its list of plans; the Watch can ask the iPhone to open that list. A handover that arrives before the Watch knows its iCloud account is kept on the Watch until it does, and a sync health note like the iPhone's (dates and one-word results) stays on the Watch. With iCloud off on the Watch, it shows the readings its iPhone handed over since then. The Watch never has your API keys or a login.

## News

News reads public sources with no Tokenroom account or provider credentials: OpenRouter's model list (`openrouter.ai`), official changelogs and blogs (`code.claude.com`, `openai.com`, `learn.chatgpt.com`, `github.com`, `blog.google`, `deepmind.google`, `antigravity.google`, `github.blog`, `cursor.com`, `docs.devin.ai`, `docs.z.ai`, `openrouter.ai`, `mistral.ai`, `ollama.com`), opt-in provider status (`status.openai.com`, `status.claude.com`, `githubstatus.com`, `status.openrouter.ai`, `status.x.ai`, `status.deepseek.com`), public articles from curated voices (`simonwillison.net`, `oneusefulthing.org`, `karpathy.bearblog.dev`, `borischerny.com`, `importai.substack.com`, `interconnects.ai`, `latent.space`, `magazine.sebastianraschka.com`), and industry discussion (`techmeme.com`, `huggingface.co`, `theverge.com`). A new install follows four of the voices; an update never follows a source by itself. The sources receive ordinary network request information, such as your IP address and the requested public feed. In the background News checks official changelogs and blogs about every 15 minutes, followed status every 10, the model list every 30, and voices and discussion every 3 hours; while News is on screen, every 5, 5, 15 and 30 minutes. iOS decides when background checks run. A source that fails or asks to wait is checked less often. Tokenroom sends no usage readings, keys, saved library or read history with these requests.

Following a voice is a local choice in Tokenroom. Profiles open on `x.com` in your browser; Tokenroom does not read X timelines, use an X API key or sign you in. Opening a profile or original article uses your browser's own session and the destination's privacy practices.

Skills requests public listing metadata from `clawhub.ai` while its screen is open: up to 30 records for a ranking, and for Picks also up to 100 from ClawHub's development category. Picks are chosen on this device. Which tools you have connected affects their order there and is never sent. The last copy of each list, with when it was checked, is kept in the app's own Application Support storage on this device (`News/skills.json`), outside the App Group and iCloud; saving an item retains its displayed metadata and ranking/check date locally. ClawHub's skills are community uploads it doesn't review. Tokenroom never downloads or executes skill files. The optional Explore link opens `skills.sh` in your browser.

News follows, saved metadata and read state stay on this device. They are not relayed through private iCloud or to the Watch, and widgets do not display them. The iPhone’s News cache and follow choices use the App Group; its saved/read library is separate app-owned storage. On iPhone News is a tab. On Mac it remains off until enabled in Settings › News or the News window.

## What Tokenroom does not store or send

- another tool's login, beyond the short-lived Claude, Grok Build, and Codex recovery described above (a plan sign-in on the iPhone is Tokenroom’s own item on that iPhone, not a copy of another tool’s login and not the Mac’s recovery item)
- private account email addresses, display names, account IDs, or organization names, beyond the iCloud account fingerprint described below. Public publisher and skill-owner names are intentionally retained as News attribution
- prompts, chats, or file contents
- payment details

If you delete Tokenroom's data in iCloud settings, each Mac and iPhone that notices remembers it, so it doesn't put the data back on its own. To tell which iCloud account it was for, it keeps a short one-way fingerprint of the anonymous ID CloudKit gives Tokenroom for that account (the first 8 hex characters of its SHA-256), in that device's local settings: the app's own preferences on a Mac, the App Group settings on an iPhone. It's kept only after such a deletion, and removed when you start again (turning Send readings to iCloud off and on on the Mac, or Delete Tokenroom data from iCloud on the iPhone) or when Tokenroom finds its data back. It never leaves the device and is never put in an iCloud record.

Tokenroom does not send traffic through a third party. Its usage requests identify themselves as Tokenroom, except two that must look like the tool whose login they use: Claude's usage call sends Claude Code's client name, and Devin's sends the Devin app's client details with its key. Renewing Claude, Grok Build, or Codex calls the token hosts named above with the refresh token already on this Mac. On the iPhone, plan sign-ins and renewals go to each company's token host with its own public client, as described above.

## Sign out

Turning a provider off, or quitting Tokenroom, stops Tokenroom from reading that login. It does not sign you out of the provider. Renewing Claude, Grok Build, or Codex writes the new tokens into that tool's login and does not sign the tool out. Removing a key in Settings deletes it from the Keychain.
