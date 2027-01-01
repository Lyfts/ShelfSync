# ShelfSync for KOReader

[![Latest release](https://img.shields.io/github/v/release/Lyfts/ShelfSync?style=for-the-badge&color=orange)](https://github.com/Lyfts/ShelfSync/releases/latest) [![Total downloads](https://img.shields.io/github/downloads/Lyfts/ShelfSync/total?style=for-the-badge&color=blue)](https://github.com/Lyfts/ShelfSync/releases) [![Platform](https://img.shields.io/badge/Platform-KOReader-success?style=for-the-badge&logo=koreader)](https://github.com/koreader/koreader) [![License](https://img.shields.io/github/license/Lyfts/ShelfSync?style=for-the-badge)](LICENSE)

A KOReader plugin to synchronize your reading progress, notes, reviews, and reading status to [The StoryGraph](https://thestorygraph.com), [Hardcover](https://hardcover.app), [Goodreads](https://goodreads.com), [Fable](https://fable.co), [Pagebound](https://pagebound.co), and/or [LibraryThing](https://www.librarything.com). All services are optional and can be linked and tracked independently, side by side, from the same install.

> [!CAUTION]
> **Disclaimer**: StoryGraph, Goodreads, and LibraryThing use unofficial integrations based on session cookies. Hardcover, Fable, and Pagebound use their services' APIs (Pagebound uses the same API as its website). Any integration may break if a service changes its website or API.

## Supported Services

| Service | Progress | Statuses | Notes & Highlights | Reviews | Editions | Sign-in |
| --- | --- | --- | --- | --- | --- | --- |
| [StoryGraph](#storygraph) | Read & write | All 5 | Yes | Quarter-star | Yes | Email/password in KOReader, or browser cookies |
| [Hardcover](#hardcover) | Read & write (pages) | All 5 | Yes | Half-star | Yes | OAuth (QR / device code), or API token fallback |
| [Goodreads](#goodreads) | Write only¹ | All 5¹ | Yes | Quarter-star | No | Browser cookie, or self-hosted cookie refresher |
| [Fable](#fable) | Read & write + streaks | No Paused | Highlights | Quarter-star | No | Email/password in KOReader |
| [Pagebound](#pagebound) | Read & write | All 5 | Forum notes & highlights | Half-star | No | Email/password in KOReader |
| [LibraryThing](#librarything) | Status only² | To Read / Reading / Read² | No | Half-star | No | Username/password in KOReader, or browser cookies |

¹ **Goodreads limitations**: Goodreads doesn't expose your current page position to read back, only your shelf (status), so **Jump to a service's position** isn't available and background sync can't tell when your local progress is behind Goodreads — it always pushes forward. Paused and Did Not Finish can be set, but aren't reliably read back.

² **LibraryThing limitations**: LibraryThing doesn't track reading progress, so nothing is sent while you read. ShelfSync syncs status instead: *Currently reading* and *To read* are collections, and a book is *Read* once its latest reading date has a finished date (re-reading adds new reading dates while keeping earlier ones). Finishing a book sets the finished date and moves it to the collection chosen under **Tools > ShelfSync > Settings > Service-specific options > LibraryThing read collection** (*Your library* by default, or any custom collection such as *Read but unowned* — a book in a non-default collection also counts as *Read*). `librarything.com` is behind Cloudflare, which can occasionally block requests with a browser check until it clears.

## Installation

1. Download the [latest release](https://github.com/Lyfts/ShelfSync/releases/latest) and extract `shelfsync.koplugin` into your KOReader `plugins/` folder.
2. Open **Tools > ShelfSync > Connections** in KOReader, enable the service(s) you want to use, and sign in.

### Optional config file & cookie helper

Most services can be signed into directly inside KOReader. If you prefer configuring credentials via file — or if you're importing browser cookies for StoryGraph, Goodreads, or LibraryThing — copy `shelfsync_config.example.lua` to `shelfsync_config.lua` inside the plugin folder. Its `storygraph`, `hardcover`, `goodreads`, and `librarything` sections are all optional; leave unused sections blank or omit the file entirely.

> [!TIP]
> **Automatic cookie helper (StoryGraph, Goodreads, LibraryThing)**: Instead of copying cookies out of browser DevTools by hand:
>
> 1. Log in to StoryGraph, Goodreads, and/or LibraryThing in a browser on your computer (the script only reads existing cookies).
> 2. Download `shelfsync-fetch-cookies.zip` from the [latest release](https://github.com/Lyfts/ShelfSync/releases/latest), extract it, and run `fetch-cookies.sh` (macOS/Linux) or `fetch-cookies.bat` (Windows). Requires Python 3; it uses [uv](https://docs.astral.sh/uv/) automatically if installed, otherwise run `pip install browser_cookie3==0.20.1` first.
> 3. The script writes the cookies directly into `shelfsync_config.lua` — nothing is sent anywhere else. Copy that file into `plugins/shelfsync.koplugin/` on your e-reader. Run with `--help` for options such as `--browser firefox` or `--service librarything`.

## Authentication

### StoryGraph
Open **Tools > ShelfSync > Connections > StoryGraph > Log in** and enter your email and password. ShelfSync saves only the session and remember-me cookies returned by StoryGraph, not your password. Log in again if your session expires.

If Cloudflare blocks login on your device, import browser cookies with the [cookie helper](#optional-config-file--cookie-helper) or manually:

1. Log in to [thestorygraph.com](https://thestorygraph.com) in your browser.
2. Open Developer Tools (`F12`) > Application/Storage > Cookies.
3. Copy `_storygraph_session` and `remember_user_token` into the `storygraph` section of `shelfsync_config.lua`, or paste them into **Tools > ShelfSync > Connections > StoryGraph**.

### Hardcover
Open **Tools > ShelfSync > Connections > Hardcover > Sign in with Hardcover (OAuth)** and scan the inline QR code (or visit the shown link and enter the code). When signed in, ShelfSync uses OAuth and refreshes the session automatically, falling back to an API token only when OAuth is signed out or rejected.

API-token fallback:
1. Copy your API token from [hardcover.app/account/api](https://hardcover.app/account/api).
2. Paste it into the `hardcover.token` field in `shelfsync_config.lua`, or open **Tools > ShelfSync > Connections > Hardcover > Hardcover API Token fallback** in KOReader.

### Goodreads
Goodreads accounts are linked through Amazon, so a valid session is a bundle of cookies rather than one or two named values, and it can go stale periodically due to Goodreads' AWS WAF bot check.

**Recommended (automatic):** [`goodreads-cookie-refresher`](https://github.com/Lyfts/goodreads-cookie-refresher) is an optional self-hosted Docker service that keeps a logged-in browser session alive on your network and supplies fresh cookies automatically — covering both initial setup and future refreshes. Configure its URL (and optional token) under **Tools > ShelfSync > Connections > Goodreads**.

**Manual setup:** Grab the browser's pre-assembled `Cookie` request header instead of copying cookies one by one:
1. Log in to [goodreads.com](https://goodreads.com) in your browser.
2. Open Developer Tools (`F12`) > **Network** tab, then reload the page.
3. Click any request to `www.goodreads.com`, open its **Headers** panel, and find the `Cookie` row under **Request Headers** (not Storage/Application > Cookies, and not `Set-Cookie` under Response Headers). If it isn't visible, toggle "Raw headers".
4. Right-click > **Copy Value**, and paste it into `goodreads.cookie` in `shelfsync_config.lua` or into **Tools > ShelfSync > Connections > Goodreads > Goodreads Cookie**.

Without the Docker refresher, syncing pauses when the cookie goes stale until you paste a fresh one.

### Fable
Open **Tools > ShelfSync > Connections > Fable > Log in** and enter your Fable email and password. ShelfSync refreshes tokens automatically and caches your password on the device (encrypted at rest when `libcrypto` is available, otherwise plaintext) so it can silently sign in again if the refresh token stops working. **Log out** clears the cached password and tokens.

> [!TIP]
> If you signed up to Fable with **Google or Apple**, add a password in the Fable app under **Account settings** first, then log in here with that email and password.

### Pagebound
Open **Tools > ShelfSync > Connections > Pagebound > Log in** and enter your Pagebound email and password. ShelfSync signs in through Firebase, exchanges that session for a Pagebound API token, and refreshes it automatically. Your password is cached on the device (encrypted at rest where available) to recover if the refresh token stops working. **Log out** clears cached credentials.

> [!TIP]
> If you usually sign in to Pagebound with **Google or Apple**, reset the password for your account's email address through Pagebound, then log in here with that email and password.

### LibraryThing
Open **Tools > ShelfSync > Connections > LibraryThing > Sign in with LibraryThing** and enter your username and password. ShelfSync caches your session and password (encrypted at rest where supported) so it can sign back in if the session expires. **Log out** clears both.

> [!NOTE]
> LibraryThing's username/password sign-in is unofficial and may change. Your password is sent in the sign-in URL over HTTPS, and that URL may appear in server logs.

If you prefer not to enter your password, use browser cookies instead:
1. Sign in to [librarything.com](https://www.librarything.com) in a browser on your computer.
2. Run the [cookie helper](#optional-config-file--cookie-helper) with `--service librarything`, or copy `cookie_userid`, `cookie_usernum`, and `cookie_userchecksum` from Developer Tools (`F12`) > Application/Storage > Cookies > `www.librarything.com` as `cookie_userid=...; cookie_usernum=...; cookie_userchecksum=...` into **Tools > ShelfSync > Connections > LibraryThing > Session cookies** (or `librarything.cookie` in `shelfsync_config.lua`).
3. Use **Tools > ShelfSync > Connections > LibraryThing > Test connection** to verify it works.

Linking a book that isn't in your LibraryThing library adds it to **Your library** and **Currently reading**. If no LibraryThing member has added the book yet, **Link or relink** searches an external book source (just like LibraryThing's *Add books* page) and creates the work when you pick an edition. Choose the source under **Tools > ShelfSync > Settings > Service-specific options > LibraryThing book source** (Amazon.com by default, or e.g. *Vlaamse Centrale Catalogus* for Dutch books). Automatic linking never adds a book from an external source.

## Usage

### The Dashboard
Open **Tools > ShelfSync** to launch the full-screen dashboard (or bind the **ShelfSync: Open dashboard** gesture under **General** gestures to open it without the top bar).

When a book is open, the top card shows its cover, title, author, reading progress, linked services, last known reading status, and automatic tracking summary. From the dashboard you can:

- **Sync progress** — immediately push your current position to all active linked services.
- **Edit progress** — manually set progress across all eligible services or one service at a time.
- **Reading status** — view and update status across all linked services, a chosen subset, or one service individually.
- **Link or relink** — search, link, relink, or unlink the current book across all services from one tabbed screen.
- **Write a review** — submit a star rating and/or text review to one or more linked services.
- **Automatic tracking** — toggle automatic progress syncing for the current book (all linked services or per service).
- **Book options** — remove reading status from selected services, change StoryGraph/Hardcover editions, jump to a service's reading position, or run service-specific book actions (notes, StoryGraph Private/Owned/Favorite/dates, Hardcover rating/visibility).
- **Connections** — enable/disable services and manage accounts.
- **Settings** — configure shared sync, auto-linking, and service-specific options.

### Linking a Book
Before updates can be sent, link the open document to a book on each service you want to sync (automatically on open, or manually via **Link or relink**).

- **Link or relink** opens a full-screen dialog with tabs for each enabled service. Linked services show a checkmark on their tab, display the linked title/edition in the footer, and include an **Unlink** button to remove the local link without touching the book on the service.
- Use **Book options > Change edition** to switch editions on StoryGraph or Hardcover (other services have no edition-switching concept).
- Audio editions are filtered out of StoryGraph and Hardcover search results.
- If a newly linked book isn't tracked yet, ShelfSync marks it as Currently Reading. On StoryGraph, if another edition is already *Currently Reading* or *Want to Read*, ShelfSync links that edition without changing its status.

### Reading Status
Open **Reading status** on the dashboard to update all linked services, a chosen subset, or a single service (when only one service is linked, it opens straight to the status list).

- When online, ShelfSync refreshes remote statuses before showing the menu and offers to mark services with no known status as Currently Reading.
- Supported statuses (including Paused and Did Not Finish where available) are shown automatically, and any service that doesn't support a chosen status is reported.
- To remove a book's reading status while keeping its local link, use **Book options > Remove reading status from services**.

### Updating Progress & Notes
- **Sync progress** sends your current reading position to all eligible linked services.
- **Edit progress** lists each linked service with its current progress. Update all eligible services together or pick a single service to enter a local page, a percentage, or (when the edition's page count is known) an exact edition page. Before sending, ShelfSync previews each service's target value and warns if an update would move progress backward or overwrite an unknown position. Manual edits work even when automatic tracking is disabled.
- **Notes & highlights**: Highlighting text in KOReader lets you send quotes/notes with the current **Chapter, Page, and Percentage** attached. Enable **Include location info in regular notes** under **Settings** to include location info in regular notes as well. Service-specific note forms live under **Book options > Service-specific book actions** (StoryGraph and Pagebound note dialogs also let you adjust the recorded position; Pagebound notes are posted publicly to the book's forum).

### Reviews
Choose **Write a review** on the dashboard (or accept the prompt when finishing a book) to open the shared review composer.

- Add a star rating (0 to 5 in quarter-star steps), review text, or both, and pick which services should receive it. Enabled, signed-in, linked services are selected by default; unavailable services show why they can't receive the review.
- StoryGraph, Fable, and Goodreads keep quarter-star ratings; Hardcover, Pagebound, and LibraryThing round down to half stars.
- If submission fails for a service, your draft stays intact so you can retry.

### Automatically Track Progress
When automatic tracking is enabled for a book and service, ShelfSync syncs progress in the background as you read:

- **Sync triggers** (configured under **Tools > ShelfSync > Settings > Progress tracking settings**):
  - **Update periodically** — syncs while paging, at most once per configured minute interval (1 minute default).
  - **Update by percentage** or **edition page interval** — syncs after advancing by the configured threshold.
  - **Sync only when a reading session ends** — records a single update with your final position when closing the book or putting the device to sleep, with no minimum threshold (and nothing sent if your position didn't change).
- **Finishing a book**: Reaching the end of a document automatically marks the book as Read/Finished.
- **Offline queue & retries**:
  - If progress can't be sent because there is no network, your latest position is queued for up to 4 weeks and sent once online, even after closing the book.
  - A finished status triggered by KOReader (e.g. end-of-book action) is also queued and retried if offline or rejected. (Statuses chosen manually in ShelfSync's menus are not queued.)
  - Queued progress isn't sent if the service already has you further ahead or if the book isn't *Currently Reading*. For Goodreads (which doesn't expose remote progress) and Fable (which can't distinguish a reread), queued progress expires after 1 day to avoid overwriting newer progress.
  - If Goodreads accepts a Finished status but fails to save the finish date, ShelfSync retries the date up to 3 times while online (at least 1 hour apart).
- **Service notes**:
  - **Fable streaks** are recorded separately on page turns using your device's time zone (or UTC if unavailable). Failed/offline streaks retry on the same day while the book stays open; earlier offline days can't be backdated.
  - **Hardcover** stores progress strictly as a page number; percentage-based progress is converted to a page number automatically before syncing.

### Gestures
Two ShelfSync actions are available in KOReader's **Gesture manager** under **General**:

- **ShelfSync: Open dashboard** — opens the dashboard directly while reading.
- **ShelfSync: Update progress for all linked books** — immediately pushes your current progress to every active linked service without waiting for the configured interval, showing per-service success/failure feedback (automatic background syncs remain silent).

## Settings

- **Service enablement & accounts**: **Tools > ShelfSync > Connections**
- **Service-specific options**: **Tools > ShelfSync > Settings > Service-specific options** (LibraryThing read collection & book source, Hardcover book suggestions)
- **Auto Book Link** (**Tools > ShelfSync > Settings > Auto Book Link**):
  - **Automatically link by provider identifier / ISBN / Title**: When opening a new document, ShelfSync tries each enabled method in that order (all enabled by default). Identifier tags in book metadata are supported for Goodreads (`goodreads:`), Hardcover (`hardcover:`, `hardcover-slug:`, `hardcover-edition:`), StoryGraph (`storygraph:`, `storygraph-edition:`), and LibraryThing (`librarything:` work ID).
  - **Never link automatically**: Comma-separated file types (e.g. `cbz, cbr`) that are never auto-linked; they can still be linked manually via **Link or relink**.
- **Shared settings** (**Tools > ShelfSync > Settings**):
  - **Progress tracking settings**: Choose between time, percentage, edition-page, or session-end syncing, default tracking on new books, and sync-on-open.
  - **Enable wifi on demand**: Briefly turn Wi-Fi on for background syncs to save battery (on supported devices).
  - **Confirm changes to book read status**: Ask before changing or removing a status (enabled by default).
  - **Include location info in regular notes**: Append Chapter, Page, and % info to regular notes.
  - **Verbose logging**: Write extra diagnostic details to KOReader's log file for troubleshooting.

## Versioning & Mandatory Updates

To prevent sync errors or data corruption if a service's API changes in a breaking way, ShelfSync periodically checks GitHub for mandatory update notices (**Tools > ShelfSync > Settings > Plugin Updates**).

- **Blocking**: When a mandatory update is required, syncing is paused and affected actions are disabled until you update.
- **Version check frequency**: Choose how often to check for mandatory updates (1 to 30 days; default is 1 day).
- **Ignore version blocks**: Bypass mandatory update blocks (use with caution, as older versions may break against changed APIs).
- **Show version alert dialog**: Disable if you prefer ShelfSync to pause silently instead of showing a popup alert.
