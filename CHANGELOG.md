# Changelog

<!-- Prefix each entry with (feat) or (fix); list features first and fixes last. -->

## Unreleased

## 2.0.0
- (feat) **Full-screen ShelfSync dashboard**: ShelfSync now opens as a full-screen dashboard directly from **Tools > ShelfSync** (moved out of **More tools**) or via the new **ShelfSync: Open dashboard** gesture. When a book is open, the dashboard shows its cover, title, author, reading progress, linked services, last known status, and automatic tracking summary, along with quick access to **Sync progress**, **Edit progress**, **Reading status**, **Link or relink**, **Write a review**, **Automatic tracking**, **Book options**, **Connections**, and **Settings**.
- (feat) **Tabbed book linking and unlinking**: **Link or relink** now opens a single full-screen dialog with tabs for each enabled service so you can search, link, and relink the current book across all services in one place. Linked services show a checkmark on their tab, display the linked title/edition in the footer, and include an **Unlink** action to remove the local link without removing the book from the service.
- (feat) **Unified Reading status menu**: View and update the current book's reading status across all linked services, a chosen subset of services, or a single service from one menu (jumping straight to the status list when only one service is linked). Opening **Reading status** refreshes remote statuses when online and offers to mark services with no status as Currently Reading.
- (feat) **Unified Edit progress picker**: Replace the old per-service progress editors with a single **Edit progress** picker that lists each linked service alongside its current progress. Update all eligible services together or one service at a time using a local page number, an edition page number, or a percentage, with a preview of each service's target value and warnings before moving progress backward or overwriting an unknown position.
- (feat) **Task-based Connections, Tracking, Book options, and Settings menus**: Replace the old per-service **Providers** submenus with shared menus organized by task:
  - **Connections** lists all services with their current state (`Connected`, `Sign in`, or `Disabled`) to enable services and manage accounts in one place.
  - **Automatic tracking** toggles automatic syncing for the current book across all linked services at once or per service.
  - **Book options** brings together **Remove reading status from services** (for one or more selected services at once), **Change edition** (StoryGraph and Hardcover), **Jump to a service's position**, and **Service-specific book actions** (StoryGraph notes/dates/private toggle, Hardcover actions, Goodreads notes, and Pagebound forum notes).
  - **Settings** groups shared tracking, auto-link, and update settings with **Service-specific options** (LibraryThing read collection and book source, plus Hardcover's book suggestions).
- (feat) **Inline QR code for Hardcover sign-in**: Signing in with Hardcover (OAuth) now shows the QR code directly alongside the link and verification code in one dialog.
- (feat) **Half-star rating display**: **Write a review** now renders half-star icons accurately for half-star ratings.
- (fix) StoryGraph: identify requests as ShelfSync instead of impersonating a browser, avoiding Cloudflare challenges that blocked searching, linking, and syncing.
- (fix) Goodreads: improve book search and auto-linking so real editions appear first and aren't matched to "Unknown Author" entries.

## 1.9.1
- (fix) Include the device's time zone when checking Fable reading progress, fixing rejected requests.
- (fix) On Kobo, send session-end reading progress before the device sleeps and turns Wi-Fi off. Sleep continues after the sync finishes or after 30 seconds.
- (fix) Pagebound: keep the original finish date and reading-goal year when a book finished offline is synced later.

## 1.9.0
- (feat) Record Fable reading streaks when reading a linked book, including when another device is further ahead. If the device's time zone cannot be detected, use UTC. Same-day failures can be retried while the book is open; earlier days cannot be backdated.
- (feat) Check Fable's current reading position before sending progress, including updates from other devices. If the position can't be checked, keep automatic updates for a later retry.
- (feat) Add a Private toggle under StoryGraph’s Update status menu.
- (feat) When a status is chosen from the "Update status" menu with Wi-Fi off, turn Wi-Fi on, wait for the connection, save the status and turn Wi-Fi off again, even without "Enable wifi on demand". On devices where ShelfSync can't control Wi-Fi, ask to turn it on instead, and say so if that's declined or it doesn't connect (all providers).
- (feat) Opening "Update status" when the book has no known status (e.g. it was opened with Wi-Fi off) now checks the book's status, turning Wi-Fi on if needed. If the book has no status, it's marked as Currently Reading. With "Confirm changes to book read status" on, you're asked first. A status the book already has is kept and ticked. This doesn't happen when KOReader has marked the book as finished or you've just removed its status (all providers).
- (feat) Show each step of a status change from the "Update status" menu: turning on Wi-Fi, checking or updating the status, the result, and turning off Wi-Fi. Each message stays on screen until the next one replaces it. Before, nothing said that a status had been saved (all providers).
- (feat) Once a status change from the "Update status" menu is done, the last message closes by itself after a few seconds, along with KOReader's menu, so you're back in the book. The same happens when opening "Update status" sends your reading position. If it changed nothing and there was no new position to send, only the message closes, so you can choose another status. If something failed, the message stays until you tap it and the menu stays open (all providers).
- (feat) Send your current reading position as soon as the open book is marked, or found to be, Currently Reading, before Wi-Fi is turned off again. Opening "Update status" while connected also sends it when the book is already Currently Reading, so you don't have to choose Currently Reading again. A position behind the one already saved there isn't sent. Goodreads doesn't say which position it has, so there it's compared with the last one ShelfSync sent from this device. A position that couldn't be sent is kept and sent later. With "Sync only when a reading session ends" on, the position is still only sent at the end of the session. Each step is shown on screen: that the book is already Currently Reading, sending the position, and whether it was updated, already up to date, or couldn't be sent. Before, pages read while the status was unknown (e.g. after opening the book with Wi-Fi off) weren't sent until the next page turn, and not at all if the book was closed first (all providers).
- (feat) Goodreads: when a status change, a status check or a progress update from the menu fails, the message now says why: Goodreads' bot check blocked it (try again in a few minutes), or Goodreads didn't answer.
- (fix) Sync progress for private StoryGraph books and read their current progress correctly.
- (fix) Keep the book's known status when looking it up again fails, e.g. when Goodreads answers with its bot check. Before, the status was forgotten and reading progress stopped being sent until a later lookup worked (all providers).
- (fix) Keep the book's known status when a status chosen from the "Update status" menu can't be saved. Before, the failed change made the book look like it had no status, so nothing was ticked in the menu and reading progress stopped being sent (all providers).
- (fix) Goodreads: when Goodreads accepts a new shelf but the book page can't be read back afterwards, treat the book as being on that shelf. Before, a book just marked Currently Reading could still be seen as having no status, so its reading progress was never sent.
- (fix) Goodreads: progress stopped by Goodreads' bot check is no longer counted as sent, so it's kept and sent again later.
- (fix) Goodreads: the log now says why a status lookup or update failed (no network, a cancelled request, the bot check, or a book page without your shelf), instead of only "Could not extract CSRF token".
- (fix) Goodreads: show the "session expired" message when the cookie is rejected. Goodreads usually sends an expired session to its sign-in page rather than refusing it outright, which went unnoticed, so updates just failed silently.
- (fix) Keep the book's known status ticked in the "Update status" menu, with "Remove" available, when the menu is opened with Wi-Fi off. Opening it offline used to clear the status until Wi-Fi came back on (all providers).
- (fix) Leave Wi-Fi on after a status chosen from the "Update status" menu is saved while Wi-Fi is on. If "Enable wifi on demand" had turned it on in the background, it used to be turned off again once that finished.
- (fix) Goodreads: a status change, removal or progress update that ends up on the sign-in page, as the session has expired, is no longer counted as saved.
- (fix) Don't send a position saved to be sent later once the book has been finished and started again from the "Update status" menu, as it's from the earlier reading (all providers). Hardcover and Pagebound: nor if the book was started again on their site.
- (fix) Goodreads: when the homepage shows that the session has expired, try Cookie Auto-Refresh, if it's set up, before reporting it and turning Goodreads syncing off.
- (fix) When a book is finished and started again from the "Update status" menu without closing it, record where the new reading was left off, even if that's before the last position sent in the earlier one (all providers).
- (fix) Goodreads: the log no longer shows which books were looked up or updated in the addresses it lists, unless verbose logging is on.
- (fix) Include books finished through ShelfSync in the Pagebound reading goal for the year they were finished.

## 1.8.6
- (fix) Send the page you're on, not the one the book was opened at, when pages were turned before the book's status was known, e.g. while reading offline. This affected "Sync immediately when opening a book" and the "Update progress" gestures.

## 1.8.5
- (feat) Add "Sync only when a reading session ends" to record one final progress update when a book is closed or the device sleeps, instead of at every time, percentage or page threshold. Progress is recorded without needing to reach a threshold, and no entry is added if the recorded position hasn't changed since the last sync.
- (fix) Keep the highlight "Add note" action available while a book's remote status is still loading, or when it is Read, Did Not Finish or To Read. It no longer greys out after reopening a book or connecting Wi-Fi until the status lookup succeeds.
- (fix) Retry StoryGraph requests after yielding briefly to KOReader's UI when a subprocess is dismissed, so the same tap doesn't immediately cancel the retry too.

## 1.8.4
- (fix) Don't send a jump, e.g. following a link, a table of contents entry or Go to page, as reading progress. Going back afterwards sent nothing, so the jump stayed as your progress. Jumps are recognised by the location KOReader saves to its history before them. Pages read from there are still sent as usual, and closing the book with no page turned since a jump uses the page it started from.

## 1.8.3
- (fix) Stop retrying a book's status lookup when the reader sleeps, Wi-Fi drops (with "Enable wifi on demand" off) or the provider is turned off. The retries kept going, so sleeping and waking while the lookup failed added more each time, and a provider that had been turned off could still look the book up and mark it as Currently Reading.

## 1.8.2
- (feat) Choose file types (e.g. cbz for manga) that are never linked automatically, under Settings > Auto Book Link.

## 1.8.1
- (feat) Send Goodreads ratings in quarter stars, now that Goodreads takes them, instead of rounding down to whole stars.
- (feat) LibraryThing: when "Link book" finds no work (e.g. a new translation no member has added yet), search a book source such as the Vlaamse Centrale Catalogus or Amazon, and add the picked edition to create it.
- (fix) Don't ask to mark a book that's Read on LibraryThing as reading again when it's opened at its end; LibraryThing has no reading progress to sync.

## 1.8.0
- (feat) 🌟 Add LibraryThing sync: sign in with a username and password or browser session cookies (which the cookie helper can fetch with `--service librarything`), link books (adding one to your library if needed), sync Currently reading / To read / Read through LibraryThing's collections and reading dates, set the finished date (a re-read gets reading dates of its own, keeping the earlier ones), choose which collection read books go to (Your library by default), and save ratings and reviews. LibraryThing has no reading progress, so none is sent. 🌟
- (fix) Say why "Link book" couldn't search (e.g. no network), instead of doing nothing (all providers).

## 1.7.0
- (feat) 🌟 Keep progress and finished status from KOReader that can't be sent (e.g. with Wi-Fi off) for up to 4 weeks, and send them once the network is back, even after the book is closed or from the file browser. On Goodreads and Fable, progress is only sent within a day. 🌟
- (fix) Run ShelfSync's handling when a book is closed, which never ran. Closing a book now sends or queues progress that hadn't been sent yet.
- (fix) Send each provider's updates one at a time, so a late response can't undo a newer status or progress change.
- (fix) Say when a status change or removal from the status menu fails, instead of failing silently.
- (fix) Show the review result when a provider rejects a review without giving a reason, instead of stopping without a message.
- (fix) Keep Goodreads finished dates accurate while preserving existing reviews and retrying date saves that fail.
- (fix) Wait for the Goodreads browser cookie refresher to return before retrying requests after WAF challenges.
- (fix) Let interrupted Goodreads requests retry after the reader handles the touch that interrupted them.
- (fix) Don't show a progress mismatch warning just after ShelfSync marks a book as Read.
- (fix) Linking a book no longer tries to mark it as Currently Reading after a failed status lookup (all providers).
- (fix) Opening a linked Goodreads book no longer does so when its shelf can't be read or is one ShelfSync doesn't track.

## 1.6.1
- (feat) Add a Goodreads account connection check that verifies the cookie and uses the configured cookie refresher when the cookie is missing or expired.
- (fix) Allow Goodreads syncing when only Cookie Auto-Refresh URL is configured, and refresh rejected cookies after HTTP 403 responses.
- (fix) Goodreads shelf changes now send the cookies that came with their CSRF token. Without them, they could get a 404 "Page not found" page.

## 1.6.0
- (feat) 🌟 Add a unified review composer to write a rating and/or review once and submit it to selected linked providers. 🌟
- (feat) Show the link method at the start of linked-book labels in provider menus.
- (feat) Turn on "Confirm changes to book read status" by default, so choosing a status or Remove from a provider's Update status menu asks first, and so do Hardcover OAuth sign-out and Fable and Pagebound log out. If you never changed this setting, turn it off under ShelfSync > Settings to keep single-tap changes.  
- (fix) Keep a Hardcover book's own privacy when its status changes, instead of resetting it to the account default. If ShelfSync can't read your Hardcover account or the book's current privacy, the status change is skipped instead of being sent as Public. Journal entries fall back to Private when the account default can't be read.
- (fix) Retry Goodreads automatic Currently Reading updates when a status read or CSRF bootstrap temporarily fails, instead of stopping after the book page is found.
- (fix) Allow Hardcover automatic linking to accept matching books even when extra contributor credits (such as narrators or translators) lower the author match score.
- (fix) Reconcile Fable status writes against system-list membership when book-detail status is missing or a write returns HTTP 409.
- (fix) Skip redundant Fable status writes when the selected status is already active, and run status-menu requests through KOReader's Trapper coroutine.
- (fix) Save the selected version check frequency correctly and allow intervals of 1–30 days.

## 1.5.0
- Guard StoryGraph page parsing against invalid or out-of-range numeric values.
- Add Hardcover OAuth device-code sign-in, based on [hardcoverapp.koplugin PR #70](https://github.com/Billiam/hardcoverapp.koplugin/pull/70). OAuth is used when signed in; the configured API token remains available as a fallback.
- Prompt Hardcover OAuth users to sign in again after a requested-scope revision.
- Confirm Hardcover journal writes using the mutation ID, without requiring journal-read access.
- Redact credentials, search terms, and personal content from logs while retaining safe request and error diagnostics.
- Prevent Goodreads session cookies from being sent if a request redirects to another host or an unencrypted URL.
- Reduce reader stalls when the GitHub version check encounters a slow or unreachable connection by adding short request timeouts ([#16](https://github.com/Lyfts/ShelfSync/pull/16)).

## 1.4.4
##### Plugin
- Show one gesture sync message listing providers being updated, followed by a combined result summary.
- Skip inactive providers from the all-provider progress gesture without showing per-provider failure popups.
- Fix Pagebound transport failures crashing while formatting error responses or being reported as authentication failures.
- Fix book syncing when Wi-Fi is turned on only when needed by waiting for it to connect before syncing.

## 1.4.3
##### Plugin
- Fix Pagebound progress updates so page-based sync sends the absolute percentage with the current edition page, matching Pagebound's own request format. Keep both values updated when syncing by percentage too.

## 1.4.2
##### Plugin
- Fix Fable progress updates failing when **Auto sync by edition pages** is enabled; percentage-based syncing is unaffected.

## 1.4.1
##### Plugin
- Refresh Fable and Pagebound account labels immediately after logging in or out.
- Improve Pagebound login feedback with separate sign-in and token-exchange stages, a longer bounded timeout for Pagebound's token exchange, and clearer transport errors. Explain why automatic tracking is unavailable and label the locally saved account without implying its session was just verified.
- Fix Hardcover sometimes failing to mark a newly linked book as Currently Reading automatically.
- Fix Hardcover note syncing.
- Prevent automatic book-status caching from using a document after it is closed or replaced while Wi-Fi is restoring.

## 1.4.0
##### Plugin
- Prevent title auto-linking from selecting unrelated search results by checking title and author similarity. Wikipedia and WikiReader EPUBs are excluded from linking and syncing.
- Add Pagebound sync support with email/password login, book linking, status updates, and page/percentage progress sync.
- Pagebound notes are published to the linked book's forum with a title showing progress and page position.
- Fixed on-demand Wi-Fi shutting off while provider requests were still running; restored Wi-Fi now stays on until all queued operations finish.

## 1.3.3
##### Plugin
- Add StoryGraph email/password login under **Account (Cookies & Tokens) > Log in**, using the mobile app's login flow and saving the returned session cookies without storing your password. Login errors identify whether the page load or submission was blocked, and manual browser-cookie entry remains available as a fallback.

## 1.3.2
##### Plugin
- Add a **ShelfSync: Update progress for all linked books** gesture under KOReader's General actions, which immediately syncs the open book's current progress to every linked provider in sequence and reports each provider's result. Gesture-triggered sync now refreshes an unknown remote reading status first, instead of incorrectly treating it as a status mismatch.
- Fable now caches the login password on the device, encrypted at rest where possible, so an expired or revoked session can silently re-authenticate without asking for the password again. Logging out clears the cached password as well as the session tokens.

## 1.3.1
##### Plugin
- Add an "Automatically link by provider identifier" setting, which takes priority over ISBN and title+author matching when auto-linking a book: Goodreads via a `goodreads:<id>` metadata tag, Hardcover via its existing `hardcover:`/`hardcover-edition:` tags, StoryGraph via its existing `storygraph:`/`storygraph-edition:` tags. New auto-link priority order is identifier -> ISBN -> title+author. Fable has no matching identifier scheme yet.

## 1.3.0
##### Plugin
- Add Fable sync support alongside StoryGraph, Hardcover, and Goodreads (linking, progress/note updates, and background sync), using Fable's official API. Unlike the other services, Fable has a real login API, so the plugin logs in directly with your Fable email and password rather than a cookie/token fetched by hand — see the README's Fable authentication section, including a note for accounts that signed up via Google/Apple.
- The StoryGraph, Hardcover, Goodreads, and Fable sub-menus are now combined into a single **Providers** sub-menu (previously listed directly under ShelfSync), and **Common settings** is renamed to **Settings**.

## 1.2.1
##### Plugin
- Add an "Enabled" toggle to each service's menu (StoryGraph, Hardcover, Goodreads), on by default. Turning it off fully pauses that service — no linking, syncing, or other actions — without losing your saved cookie/API token, and turning it back on resumes right where it left off. A service is now also treated as off until you've actually saved a cookie/token for it, instead of quietly trying (and failing) in the background.

## 1.2.0
##### Plugin
- Add optional cookie auto-refresh support for Goodreads: point the new "Cookie Auto-Refresh URL" setting at a running `goodreads-cookie-refresher` Docker container (a separate, optional self-hosted setup — see the README's Goodreads authentication section) to have it supply a session cookie automatically, both for initial setup and whenever the saved cookie goes stale from Goodreads' AWS WAF bot-challenge, instead of syncing pausing until you paste in a fresh cookie by hand.
- Fixed the reader sometimes freezing with no way to cancel — this time when automatically linking a book on opening it, auto-marking a book as Currently Reading, or picking a result while manually linking a book — if wifi had to reconnect first.

## 1.1.2
##### Plugin
- Fixed Goodreads automatic and manual book linking silently finding no matches while logged in.
- Fixed Goodreads syncing the wrong reading percentage when tracking by percentage rather than edition pages. Goodreads now sends the percentage directly instead of converting it to a page number first.
- Fixed the reader freezing with no way to cancel while manually linking a book (or re-searching from within that dialog), for all three services.

##### Scripts
- Fixed the cookie-fetching script crashing (and writing nothing) when adding a service to a `shelfsync_config.lua` that didn't already have a section for it, e.g. filling in Goodreads cookies into a config that so far only had StoryGraph set up.
- The cookie-fetching script's `--browser auto` mode now keeps whichever browser's copy of a cookie has the furthest-out expiry when the same cookie is found in more than one browser, instead of an arbitrary one.

## 1.1.1
##### Scripts
- Add cross-platform scripts (`fetch-cookies.sh`/`fetch-cookies.bat`, packaged in their own release zip) that grab your StoryGraph/Goodreads session cookies straight from a locally logged-in browser and write them into `shelfsync_config.lua`, as an alternative to copying them out of devtools by hand — see the README's Installation section.

## 1.1.0
- Add Goodreads sync support alongside StoryGraph and Hardcover, using the same session-cookie based approach as StoryGraph since Goodreads has no official API for this either — see the README for setup instructions. Goodreads has a couple of inherent limitations compared to the other two services: its website doesn't expose a way to read back your current page position, so "Jump to linked book position" isn't available and background sync always pushes progress forward instead of detecting when local progress is behind; Paused/Did Not Finish statuses can be set but aren't reliably read back either.
- When multiple services are linked for the same book, prefer Hardcover's page count for progress tracking over StoryGraph's or Goodreads', since it's the most precise (edition-level, first-party); Goodreads' is scraped and not always available, so it's now used only as a last resort.
- Automatically link by ISBN/Title is now enabled by default for all services (previously off).

## 1.0.3
- Add a "Paused" status option to the Hardcover menu, matching StoryGraph's, now that Hardcover supports it too.

## 1.0.2
- The StoryGraph and Hardcover menus are now combined into a single **ShelfSync** menu, with **StoryGraph** and **Hardcover** as sub-menus and shared plugin-wide settings (previously tucked under the StoryGraph menu's Settings) moved to a new **Common settings** sub-menu.
- Progress tracking settings, "Enable wifi on demand", "Confirm changes to book read status", "Compatibility mode", "Include location info in regular notes", and "Verbose logging" are now combined across StoryGraph and Hardcover instead of being configured separately for each — they've moved to **ShelfSync > Common settings** and apply to both services. Linking and account settings remain per-service. Existing values aren't migrated; each of these settings falls back to its default until re-set once under Common settings.
- Renamed "Jump to StoryGraph/Hardcover position" to "Jump to linked book position" in both menus for consistency.
- The top-level ShelfSync menu now has its own **About** entry with ShelfSync branding, replacing the separate About entry that used to live under each service's own sub-menu.
- Fixed the ShelfSync menu item showing up under the Documents tab instead of Tools > More tools.
- Fixed newly linked books not being automatically marked "Currently Reading" on Hardcover the way they already were on StoryGraph — linking a book with no existing status on your Hardcover shelves now adds it as Currently Reading right away, instead of silently staying unmarked (and unsynced) until a much later retry happened to catch it.
- Fixed a crash when manually linking a Hardcover book whose edition has a publisher set, caused by the publisher field being passed through as a raw object instead of its name.
- Fixed a race between the StoryGraph and Hardcover engines when a book was opened with wifi off: whichever engine's automatic wifi restore kicked off first could cause the other engine's sync to silently die instead of proceeding once the connection came up.
- Retry once on a failed network subprocess (seen on some devices as requests silently not completing) before giving up, for both StoryGraph and Hardcover.

## 1.0.1
- StoryGraph and Hardcover now share a single `shelfsync_config.lua` file (replacing the separate `storygraph_config.lua`/`hardcover_config.lua`), with independent, optional sections per service — see the README. Existing installs are migrated automatically.

## 1.0.0
- Renamed the project to ShelfSync (from storygraph.koplugin) now that it syncs to both StoryGraph and Hardcover — the plugin folder, internal require paths, and update-check/repo URLs all moved accordingly. No functional changes; existing settings and linked books are unaffected.

## 0.4.0
- Add Hardcover sync support alongside StoryGraph, so both services can be linked and tracked independently from the same install instead of needing two near-identical plugins. See the README for setup instructions.
- The StoryGraph and Hardcover sync logic now share a common engine internally; behavior and settings for each service remain independent, but "Plugin Updates" settings (mandatory update checks) are shared plugin-wide and only shown under the StoryGraph menu.

## 0.3.5
- The auto-mark-as-Currently-Reading write (added in 0.3.4) now retries a couple of times if it fails, instead of giving up permanently after a single transient failure.
- Expand the "Verbose logging" diagnostics (added in 0.3.4) to cover several more places that were previously silent on failure: the actual progress-update write, automatic wifi enabling, sync retry/reschedule points, the status-mismatch warning's fire/skip decision, and the autolink matching flow.

## 0.3.4
- An already-linked book with no status on StoryGraph now also gets automatically marked as "Currently Reading" (after a couple of retries in case it's just a momentary hiccup), instead of only ever being caught by the status-mismatch warning.
- Add a "Verbose logging" setting (off by default) for extra diagnostic detail when troubleshooting sync issues, instead of it always being on.

## 0.3.3.2
- Fix a newly linked book sometimes never actually getting marked as "Currently Reading" on StoryGraph, with no indication anything had gone wrong — the book stayed linked locally, but progress silently never synced until the status-mismatch warning eventually caught it. That auto-add step now surfaces a clear warning if it fails, instead of failing silently.

## 0.3.3
- Fix reading progress/status not being detected for some books when the page's HTML happened to be structured in a way KOReader's bundled HTML parser failed to read correctly, even though the status was set correctly on the website.

## 0.3.2
- Add an optional "Sync immediately when opening a book" setting (off by default) that tries to push progress right when a book opens instead of waiting for the first page turn or tracking interval, while still respecting the usual "don't go backwards past StoryGraph's progress" guard.
- Fixed a dormant bug where the "no baseline yet this session" leading-edge sync never actually triggered on the first page turn.
- Give a book's status fetch a couple of retries before treating it as having no status, so a one-off parse hiccup on a normal "Currently Reading" book can't trigger the "not marked as reading" warning by mistake.

## 0.3.1
- Fix the "not marked as Currently Reading" warning from 0.3.0 never actually appearing for a book with no status on StoryGraph (e.g. removed from your shelves) — a retry safeguard from 0.2.8 was unintentionally blocking the exact code path the warning depends on.

## 0.3.0
- Warn when a book's progress can't sync because its status on StoryGraph isn't "Currently Reading" (e.g. it was changed to Paused/DNF/etc. directly on the site while still being read in KOReader) — previously this failed silently. The warning offers a one-tap way to mark the book as Currently Reading again.

## 0.2.8
- Fix progress sync sometimes going quiet for the rest of a reading session: if the book's read status couldn't be determined right after opening it (e.g. a stale session cookie briefly serving a logged-out page), the plugin now retries instead of assuming sync was successfully established.

## 0.2.7
- Fix a crash at the end of some books when "Update by edition pages" is enabled, caused by a page mapping calculation returning an incomplete value once the reader passed the last page covered by the book's page map.
- Show a clear message instead of doing nothing when manually updating progress (e.g. via gesture) can't go through — for example when the book has already been marked "read" on StoryGraph.

## 0.2.6
- Fix reading progress sync sometimes failing to start (or getting stuck) when opening a book, which previously required closing and reopening the book to recover.

## 0.2.5
- Automatically mark a book as "read" on StoryGraph once progress reaches 100%, independent of KOReader's own end-of-book settings.

## 0.2.4
- Fix "Update by edition pages" not sticking/showing as selected when the linked StoryGraph edition has no page count — now falls back to percentage-based tracking with a note explaining why, instead of silently reverting the selection.
- Fix About dialog showing an outdated repo link.
- General code cleanup: removed dead code, unused requires, and unused functions.

## 0.2.3
- Fix "Update by progress" and "Update by edition pages" auto-sync options never triggering an update (only "Update periodically" worked before).
