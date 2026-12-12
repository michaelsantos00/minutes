# Minutes 0.2.2

Minutes 0.2.2 can live in the menu bar without taking a spot in the Dock.

## Menu bar

- Closing the Minutes window leaves Minutes running in the menu bar, and its Dock icon goes away until you open a window again. Recording, call detection and dictation keep working.
- Choose when Minutes shows in the Dock under **Settings → General → Show in the Dock**: **While a window is open** (the default), **Always** or **Never**. With **Never**, Minutes stays out of the Dock and ⌘-Tab, and you open it from its menu bar icon.
- Turn off **Open the Minutes window when it starts** to start in the menu bar only, for example at login.
- Opening Minutes from Spotlight, Finder or Launchpad while it's in the menu bar brings back its window.

## Update

1. Quit Minutes.
2. Open the disk image and drag Minutes into Applications, replacing the old copy.
3. Open Minutes from Applications. Coming from 0.2.0 or earlier, it may find an older copy in another folder; choose **Move to Trash** (see 0.2.1).

[Full changelog](https://github.com/michaelsantos00/minutes/compare/v0.2.1...v0.2.2)

# Minutes 0.2.1

Minutes 0.2.1 makes sure the copy of Minutes you open is the one you installed. When an update left an older copy in another folder, Spotlight or the Dock could keep opening it, and deleting a meeting still failed with “Couldn't Move Meeting to Trash”, an error 0.2.0 had already fixed.

## One copy of Minutes

- When Minutes opens and finds another copy in /Applications or ~/Applications, it asks once. An older copy offers to open the newer one. The newer copy offers to move the other one to the Trash, quitting it first if it's open. A recording in it stops and is saved.
- After the other copy goes to the Trash, apps that started it for meeting access (Claude, ChatGPT and Codex, Cursor, Muse Code, VS Code, Windsurf and Gemini CLI) start the copy you kept, with the rest of their settings unchanged. Claude Code is named so you can connect it again in **Settings → AI Agents**. Open at Login stays on.
- Choose **Keep Both** to stop asking about that copy.

## Deleting meetings

- Deleting works as described for 0.2.0: meetings in a folder under ~/Library/CloudStorage, such as Synology Drive, move to **Recently Deleted** inside the meetings folder, and other folders use the Trash.

## Update

1. Quit Minutes.
2. Open the disk image and drag Minutes into Applications, replacing the old copy.
3. Open Minutes from Applications. If it finds an older copy, choose **Move to Trash**.

[Full changelog](https://github.com/michaelsantos00/minutes/compare/v0.2.0...v0.2.1)

# Minutes 0.2.0

Minutes 0.2.0 adds read-only access for AI agents, integrations that send meetings to your other tools, and automatic cleanup for short or empty recordings. Settings now uses a sidebar, and deleting a meeting from a synced folder keeps the files available for recovery.

## Connect AI apps and agents

- Open **Settings → AI Agents** to enable access, see apps detected on your Mac, and connect or manage an agent. The welcome guide also offers app setup.
- Local setup covers Claude, ChatGPT and Codex, Cursor, Claude Code, Muse Code, VS Code, Windsurf, Raycast, and Gemini CLI. The steps depend on the client. The catalog also offers configuration for custom MCP clients.
- Connect remote MCP clients through the Minutes relay. The catalog includes setup for Grok Bot, Grok on the web, Muse, Claude Duet, Perplexity, and n8n, plus templates for custom agents and APIs. Cloud agents can reach meetings while Minutes is open on your Mac. Compatible local clients can read the library directly.
- Muse setup now shows a guide that stays open until dismissed. It explains where to paste the connection request and provides a button to copy the key Muse may ask for.
- Agents can search meetings, retrieve notes and action items, list people, check recording status, and ask what's new. The “what’s new” tool tracks each agent separately and waits for recordings and their notes to finish.

## Control what agents can see

- Agent access starts off. Connections are read-only, and sharing full transcripts is a separate setting.
- Use **Keep Private** in a meeting’s Share menu to hide it from agents and skip automatic sends. You can still send that meeting manually.
- The **Connected** list and **Access log** show which agents have read meetings. You can pause an agent, disconnect it, or reset what it has already seen.

## Send meetings to other tools

- Set up webhooks, Apple Shortcuts, and shell commands under **Settings → Send to**. Send a meeting from the Share menu or opt in to sending automatically after its notes are ready.
- Choose which parts to include, such as notes, action items, your own notes, or the transcript. You can add instructions for the receiving tool, preview the content before a manual send, test the connection, and see send results on the meeting.

## Settings and recording cleanup

- Settings groups its pages under **App**, **Meetings**, **Intelligence**, and **Connections**. Recording and Storage have dedicated pages. Clicking a sidebar item now keeps the highlighted item and the page in sync.
- Under **Settings → Call Detection**, choose a minimum length for automatically started recordings, from 15 seconds to 5 minutes, or discard recordings without transcribed speech. Both options start off. Recordings you start yourself and recordings with your own notes are kept.
- **Recent activity** under Call Detection shows when a recording was discarded and where it went.

## Reliable, recoverable deletion

- Meetings stored under macOS CloudStorage, including Synology Drive, move directly to **Recently Deleted** inside the meetings folder. This avoids the long wait and error some file providers return when macOS tries to use Trash.
- Local folders still use macOS Trash when available. Files, including saved audio, move together. If deletion fails, the meeting remains in the list. The same behavior applies to manual deletion and automatic cleanup.
- Minutes deletes from the folder it actually loaded, including folders renamed in Finder. A stale save or export can no longer recreate a meeting folder that was deleted.
- To recover a meeting from **Recently Deleted**, move its folder back into the meetings folder in Finder, then reopen Minutes. For meetings in macOS Trash, use Finder’s **Put Back**.

## Update from 0.1.0

Minutes 0.2.0 requires macOS 27 or later. Open the disk image and drag Minutes into Applications, replacing the old copy. Your meetings and settings stay in place.

[Full changelog](https://github.com/michaelsantos00/minutes/compare/v0.1.0...v0.2.0)
