# Doggo, an ambient dog copilot for your Mac

A small animated dog (or pair of dogs) that lives on your desktop.

- **Companion:** wakes with a stretch, greets you on your first session of the day, plays spontaneously with a buddy dog, and gets drowsy late at night. Perks up for a code editor, covers his eyes during long distractions, and wags when you close a distracting tab.
- **Warden:** tracks time online, sites visited, and time per site. When you've been on a distracting site for a while, he **sighs** (15 min), wants to **play fetch** (20 min, "that was a 2-mile run"), and finally **barks** and closes the tab (30 min). Thresholds, focus goals, and distracting sites are configurable in Settings.
- **Archivist:** organizes transcripts into an overview, practical takeaways, timed sections, and to-dos. Review the summary before filing it in the **Library**, where you can search by text (SQLite FTS5), browse by topic or YouTube channel, highlight passages, and ask questions with cited answers.
- **Coach:** checks in about posture, stretching, and water, reminds you to stand every hour at your Mac, and suggests a walk after two hours.
- **Calendar & Daily To-dos:** optional companion docks beneath the dogs for quick daily tasks and a synced Apple/Google Calendar view with meeting heads-up bubbles and post-meeting follow-up prompts.

Everything is stored locally in `~/Library/Application Support/Pip/`. Doggo sends the relevant transcript or goal details to Anthropic when you ask him to organize a transcript, answer a library question, or suggest goal steps. If you opt into Claude-tailored distraction redirects in Settings, crossing a daily distraction threshold also sends the active distracting site, daily totals, goals, and library summaries (and optionally today’s to-dos and calendar events if you also opt into sharing personal context).

If you turn on Library iPhone Sync, Doggo writes a PDF copy of each Library item to a folder you choose in iCloud Drive. The PDFs include summaries, highlights, chapters, to-dos, and full transcripts.

## Requirements

- macOS 14 (Sonoma) or newer
- Xcode, or just the command-line tools: `xcode-select --install`
- An Anthropic API key (optional — used for the Archivist, Library Q&A, Goal step suggestions, and opt-in Claude distraction redirects). Screen-time tracking, Calendar, To-dos, and local redirects work without one.

## Build and run

```bash
chmod +x build.sh
./build.sh
open Doggo.app
```

Move `Doggo.app` to `/Applications` to keep an installed copy. Add Doggo under System Settings › General › Login Items to start it at login.

### Running tests

```bash
swift run DoggoSelfTest
```

## First run

1. A paw icon appears in the menu bar, and the dogs appear in the bottom-right corner.
2. Open **Settings** from the paw menu and paste your API key (saved in your macOS Keychain, or read from `ANTHROPIC_API_KEY`).
3. Switch to a browser. When macOS asks, allow Doggo to control the browser so he can read the active tab’s address. You can update that permission under System Settings › Privacy & Security › Automation › Doggo.
4. To preview moods or nudges without waiting: paw menu › **Try a mood** › Sigh / Fetch / Bark / Goal redirect / Pair play.

## Using it

- **Click either dog** for a menu above that dog with **Focus walk**, **Next step**, **Playtime**, **Today**, **Goals**, **Tricks**, and **Fetch**. **Drag** the dogs to move them (position persists across restarts) and **hover** to pet them. Linger behind an ear to scratch it.
- **Tricks** in the dog menu: shake, spin, play bow, and beg from the start; dance, roll over, and play dead are learned at 3-, 5-, and 10-day focus streaks. The second dog copies each trick. **Fetch** throws a ball across the bottom of the screen; the dog chases it, carries it back, and the ball waits beside it so you can drag and flick it again.
- The dogs **roam** along the bottom of the screen: an occasional stroll, pacing on focus walks, and trotting over to greet you after time away. They hold still while a menu or bubble is open and never roam with Reduce Motion on. Turn it off under Settings › Dogs.
- The dogs notice what your Mac is doing: they groove when Music or Spotify is playing, lie down quietly and hold all bubbles while your camera is on (or your microphone is on in a call app or during a meeting), and get sleepy on low battery. They dress up for the holidays (hearts on Valentine’s Day, a shamrock hat on St. Patrick’s Day, a witch hat before Halloween, a Santa hat in December, a party hat on New Year’s Day) and put on a birthday hat each year on the day you met, with a thank-you bubble. Soft synthesized sounds are available under Settings › Dogs (off by default).
- **To-do** and **Calendar** toggles sit right under the dogs to open compact dock cards for today’s tasks and calendar schedule. Use **Add to Today** on a Library to-do or a goal step to put it on today’s list; checking it off there also marks the original done. After a meeting, **Add follow-up** adds a follow-up to-do right away.
- In **Calendar**, select a date for its agenda and use **Today** to jump back. Use a time prefix such as `3pm Sync` for a timed event in a connected calendar, or choose **On this Mac** for a local event.
- Open **My Dogs › Manage dogs** from the paw menu to choose Classic Doggo, the black dog, or both. You can also add up to two photos or crop two dogs from a shared photo and adjust their illustrations. Photo processing and storage (`dogs/*.jpg`) stay on your Mac.
- **Goals & Next step:** open **Goals** from the paw menu to write your own steps or ask Doggo for suggestions. Pick a next step, attach links, and set one-time check-ins. Mark a step done and click the guide’s raised paw for a high five.
- **Goal reminders** in Settings lets you set weekday and weekend hours for your guide’s speech bubbles (defaults: 5–9 p.m. weekdays, 9 a.m.–9 p.m. weekends). Scheduled check-ins wait for an available window and can be postponed for an hour without suppressing automatic daily suggestions.
- **Walk me** starts a 25-minute focus walk. Doggo trots beside the countdown and redirects distracting active tabs in Chrome, Safari, Arc, Brave, or Edge when macOS Automation permission is granted. With the calendar assistant on, a walk that would run into a meeting is shortened to end two minutes before it, and the meeting heads-up still appears mid-walk with **End walk & join**. The Coach holds its reminders while a meeting is in progress.
- **Screen Time** in the paw menu shows **Today**, **Weekly report** (delivered Sundays after 6 p.m.), and **Websites** (sortable by visits or time with daily breakdowns).
- **Accessories** under **My Dogs** tracks your focus streak (25+ minutes of tracked focus per day, including reading in Doggo Library or planning in Goals). The Trail bandana unlocks after 7 days in a row and the brass tag after 14.
- **Library:** paste a transcript, click **Organize transcript**, review the title, summary, and topic (or YouTube channel), then **File transcript**. Select text in either the summary or transcript to save highlights and jump directly to timestamps.
- In **Library › iPhone Sync**, choose a location in iCloud Drive. Doggo updates the **Doggo Library** folder after saves. Open it on your iPhone under **Files › iCloud Drive**.

## How the tracking works

Every 5 seconds Doggo checks the frontmost app. For supported browsers he asks for the active tab's URL off the main thread and counts time against that site. No input for 2 minutes counts as away. A distraction streak is time on sites in your distracting list, with a one-minute grace period for leaving. Focus time counts active time away from those sites (including time spent in Doggo’s Library and Goals windows). Reports use Monday through Sunday and save daily JSON files in `~/Library/Application Support/Pip/activity/`.

Doggo counts a visit when a site becomes active. Returning after switching apps/sites or being away counts again; reloading or browsing consecutive pages on the same host continues the visit.

## Project layout

```
Sources/
  DoggoMain/
    main.swift              Executable entry point
  Pip/ (DoggoCore)
    DoggoApp.swift          App setup, floating panel, menu-bar item, windows
    AppState.swift          Moods, nudges, rollover, pair play, archivist draft
    DogView.swift           Animated dog renderer (SwiftUI Canvas)
    PairPlay.swift          Two-dog interplay animations and choreography
    DogAppearance.swift     Saved dog profiles, photo files, desktop selection
    DogPhotoImport.swift    Local photo recognition, cropping, and coat colors
    MyDogsView.swift        Photo review and illustration editing
    CompanionView.swift     Speech bubble, menu, to-do & calendar docks
    CompanionPanels.swift   Walk progress, reports, accessories, Coach UI
    Panels.swift            Warden stats, paste box, review form
    WindowStyle.swift       Shared window styling and palette
    Prefs.swift             UserDefaults settings and Keychain API key helper
    ActivityTracker.swift   Screen-time tracking, visit counting, streaks
    WebsiteActivity.swift   Site visit/time aggregation and daily breakdowns
    WebsitesView.swift      Websites explorer window
    FocusHistory.swift      Focus goals, streaks, weekly reports, Coach timings
    DistractionRedirect.swift Time-aware local & opt-in Claude redirect engine
    DailyTodos.swift        Daily to-do persistence and midnight rollover
    CalendarEvents.swift    Local calendar event persistence and day index
    CalendarSync.swift      EventKit calendar sync, meeting links, briefings
    Goals.swift             Goal plans, links, next steps, check-ins
    GoalsView.swift         Goal editing, suggestion review, next-step panel
    GoalReminderSchedule.swift Weekday/weekend reminder window math
    BrowserBridge.swift     Background AppleScript runner for browser tabs
    ClaudeClient.swift      Anthropic Messages API client
    Transcript.swift        Transcript model + organize / Q&A prompts
    TranscriptFiling.swift  YouTube channel lookup and filing helpers
    TranscriptParagraphs.swift Caption paragraphing and UTF-16 projection
    TranscriptTimecode.swift Timecode parsing helpers
    TranscriptReader.swift  Summary, timed transcript, and saved highlights
    TranscriptImportView.swift Paste, organize, review, and file workflow
    LibraryStore.swift      SQLite + FTS5 storage and search
    LibraryView.swift       Library browser, search, to-dos, and Q&A
    SettingsView.swift      API key, thresholds, redirects, distracting sites
Tests/
  DoggoSelfTest/
    main.swift              Automated test suite (run via `swift run DoggoSelfTest`)
```

## Notes

- Each rebuild changes the ad-hoc signature, so macOS may ask again for Automation or Keychain access. Click Allow.
- The model defaults to `claude-sonnet-5-5`; change it in Settings.
- Search is keyword-based (SQLite FTS5).
