---
title: "Task manager"
description: "See what every tab, frame, extension and service takes of the processor, the memory and the network, find the one that keeps your Mac busy, and end it."
---

When the fans spin up or OpenArch feels slow, the task manager shows what is behind it: every process of OpenArch with its share of the processor, its memory and its network traffic, heaviest first. It is Chrome's task manager, as Arc had it, with OpenArch's own names for your tabs. A busy ad in a frame somewhere has its own row, and the row says which tab it is in.

## Open it

Choose **Fenster › Task-Manager** (Window), or type "Task-Manager" in the [command bar](/browsing/command-bar/). It has no shortcut of its own; give it one under **Settings › Tastatur** if you use it often.

OpenArch measures only while the window is open, once a second. The first numbers appear after a second or two.

## What the rows are

Every row is one process.

| Row | What it is |
| --- | --- |
| **OpenArch** | OpenArch itself: its windows, the sidebar and Chrome's browser side |
| a tab's title | the page of a tab, with its icon and, below, its space |
| **Subframe: https://…** | a frame from another site inside a page, such as an ad or an embedded video, which Chrome runs in a process of its own. Below is the tab it is in. |
| **Extension: …** | an extension |
| **Service Worker: …** | a site's worker that runs without a page |
| **GPU Process**, **Utility: …** | Chrome's own services: graphics, network, audio, storage |

The names that are not your tabs' come from Chrome, in your Mac's language.

Chrome puts pages of one site into one process where it can. Then they share a row: the row has the first tab's name, and the line below lists what else runs in the process. A frame's process can serve several tabs; the line below names up to three and counts the rest.

## The numbers

| Column | What it shows |
| --- | --- |
| **CPU** | the processor time over the last second, in percent of one core, as in Activity Monitor. A process that uses two cores fully shows 200 %. From 50 % the number is orange, from 100 % red. |
| **Speicher** (memory) | the memory the process holds |
| **Netzwerk** (network) | what it sends and receives per second |

Click a column's title to sort by it; click again to turn the order around. The window opens sorted by **CPU**. The bottom line adds up the processor time and the memory of all rows.

## Go to the tab

Double-click a row to show its tab, in whichever space it is. For a frame, that is the tab the frame is in. **Zum Tab wechseln** at the bottom and in the row's context menu does the same. Rows that belong to no tab, such as an extension or the GPU process, lead nowhere.

## End a process

Select a row and click **Prozess beenden**, or right-click the row. The process ends at once, with everything in it.

- **A frame:** the frame stops; the rest of its page keeps running.
- **A tab that is not on screen:** the tab [goes to sleep](/sidebar/tabs/#sleeping-tabs). It keeps its place and loads again when you open it.
- **A tab on screen:** its page goes blank, and a message **Die Seite wurde beendet** offers **Neu laden**. <kbd>⌘R</kbd> works too.

OpenArch itself cannot be ended here.

:::caution
What a page had not saved is lost when its process ends: a form you were filling in, a draft.
:::

## What is not listed

Pages that run with Safari's engine, as [streaming services](/browsing/protected-media/) do, are not Chrome's processes and have no rows.
