# MediaFlow 12.2.0.583

Matches the MediaFlow website v583.

## Opens much faster
MediaFlow no longer sits on "Loading your MediaFlow…" while it prepares your account. It now reads, decodes and brings your saved copy up to date in one background step, and hands it to the screen without copying it. Before, a big Library was copied between threads three times on every launch, which could take seconds.

## The MediaFlow system's own goal
Next to a task's minimum and maximum, the MediaFlow system now has its own amount:
- **Catch everything up:** **to catch up**, which is what this category (or its group) needs to reach the one you've consumed the most.
- **Strictly balanced and the linked systems:** **to even out**, which is what it needs to reach the average of everything over the balance window.
- **Current system:** no extra amount.

It shows in the task's reasons and on the task progress card ("GOAL 3–5 · CATCH UP 19"). Settings → **Task progress finishes at** has a third choice, **MediaFlow system**, which reaches 100% at that amount.

## A live system bar while you log
The task progress card in Logging shows how far the system has to go, for example "Catching up Films · 34 h left". The bar moves as you add titles, before you save: "(−3 h in this log)".

## A clearer amount on a title's page
The amount in a title's Log panel has its own space: − and + on the sides, and the number large in the middle with the unit under it. Any unit name fits ("episodes", "chapters", "sessions", …) and is never split across lines. You can tap the number to type any amount; long numbers shrink to fit. The quick adder now has its own line underneath.

## Also in this release
Everything from 12.1.0.582, which never published because GitHub had no free Apple-silicon Macs for its iOS build:
- **In-app updates:** a popup when a new version is out. Android installs it, Windows installs it silently and reopens, a Linux AppImage replaces itself, and Mac downloads and opens the .dmg. Settings → Updates covers checking, the popup, automatic updates and how often to check.
- **Roomier add-title and add-collection pickers:** the tools sit behind a Tools button.
- **One MediaFlow System card in Settings.**

The iOS and Mac builds now run on GitHub's Intel Macs so they don't get stuck again. The Mac app still runs natively on Apple-silicon Macs.
