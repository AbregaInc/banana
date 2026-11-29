+++
title = "Migrate from Reclaim to Banana"
description = "Switch from Reclaim Calendar Sync to Banana Busy blocks across iPhone, iPad, Mac, the web app, notifications and booking links without duplicate Busy blocks."
published = 2026-11-29
updated = 2026-11-29
author = "Banana team"
category = "Calendar guide"
draft = false
+++
You can move from Reclaim Calendar Sync to Banana without leaving gaps in your availability or stacking duplicate **Busy** blocks across your Google calendars. Connect your Google accounts in Banana first, turn off Reclaim's sync policies so Reclaim removes its own copies, and let Banana replace them on your next sync.

```screenshot
src: /assets/img/guides/busy-example.webp
width: 1120
height: 346
alt: A dentist appointment and travel time on Personal reserve one Busy block on Work.
caption: Once Reclaim removes its synced copies, Banana writes private Busy blocks on your enabled calendars.
```

## Before you turn off Reclaim

Banana connects to Google accounts across iPhone, iPad, Mac and the web app. Calendars that live only in Outlook or iCloud are unsupported, so keep a separate sync rule running only if you still need one of those outside Google.

1. Open Banana on iPhone, iPad or Mac and connect all of the Google accounts you want to sync.
2. Open Settings, go to **Accounts & calendars**, then **Calendar visibility**, and review **Blocks my time**. Calendars you own block time by default; shared calendars do not unless you switch them on.
3. Open Settings, go to **Calendar**, and confirm **Busy blocks** is on. It turns on when you connect your first Google account, and your choices sync to all of your devices, the web app, event alerts and booking links.

## What happens while both apps overlap

You do not need to shut down Reclaim before setting up Banana. While both apps read and write the same Google accounts, Banana treats existing Reclaim **Busy** blocks as active busy coverage instead of writing a second layer of **Busy** blocks on top of them.

Across iPhone, iPad, Mac and the Banana web app, a Reclaim sync copy whose original event is on a connected calendar folds behind the original event. Unconnected Reclaim **Busy** placeholders stay off your timeline and out of your event alerts, while continuing to hold your busy time on booking links. Ordinary events that Reclaim tracked on your calendars, such as a recurring lunch, stay intact.

Keep the overlap brief. If Reclaim is still watching a calendar where Banana writes a new travel block or mirrors an event from a third account, Reclaim can copy that new Banana block onto another calendar.

## Hand off from Reclaim to Banana

1. Sign in to Reclaim and open **Calendar Sync**.
2. Turn each Google sync policy **Off** (or delete the policy). Turning a sync policy off tells Reclaim to remove the synced **Busy** blocks it created on your destination calendars.
3. Wait a few minutes for Reclaim's deletions to clear in Google Calendar. Do this before deleting your Reclaim account or revoking Google access, because Reclaim warns that deleting an account with active sync policies can hit Google rate limits and leave leftover Busy blocks behind.
4. Turn off or delete any Reclaim Habits, Tasks, Smart Meetings or buffer policies you are replacing with Banana routines or travel blocks. You can also turn on **Pause Scheduling** under Reclaim's account settings.
5. Open Banana on iPhone, iPad or Mac so it syncs with Google Calendar and writes its own private **Busy** blocks across your enabled calendars, including travel time and any all-day events where you chose **Block this day**.
6. Check one destination calendar on its own in Google Calendar to confirm **Busy** blocks cover your commitments, and check your Banana booking link to confirm blocked hours stay unavailable.
7. Once everything looks right, remove Reclaim's access under [Google Account permissions](https://myaccount.google.com/permissions).

## If you already disconnected Reclaim

If you deleted your Reclaim account or revoked its Google access while sync policies were still active, older Reclaim **Busy** blocks may still sit in Google Calendar. Banana never edits or deletes events created by another app.

Those leftover Reclaim placeholders stay hidden from your timeline and event alerts across your devices and the web app, and they keep holding busy time on your calendars and booking links. If the original meeting moves or is cancelled later, delete the leftover Reclaim **Busy** block directly in Google Calendar so the old slot opens back up. If you configured Reclaim to mirror events with their real titles from an unconnected calendar outside Google, those titled events remain visible in Banana.

[How Busy blocks work](/guides/how-busy-blocks-work/) · [Banana vs Reclaim](/compare/banana-vs-reclaim/) · [Explore Banana Calendar](/calendar/) · [Get help with a connection](/support)
