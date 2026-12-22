# MediaFlow 12.0.0.582

A big update. Matches the MediaFlow website v582.

## Choose your MediaFlow system
Settings → **MediaFlow system**:
- **Current MediaFlow**: works as it always has (weights, neglect, repetition and balance).
- **Strictly balanced**: equal time for everything, whatever the quantity. Whatever is furthest behind in minutes goes next, for a **duration goal** (45 min by default), counted over the last 7 days, the last 30 days or all time.
- **Linked: current picks, balanced amounts**: the current system picks the category, and the amount is the duration goal.
- **Linked: balanced picks, current amounts**: whatever is furthest behind goes next, and the amount follows the current system.
- **Linked: blend**: a slider from 0% (current) to 100% (strictly balanced) sets how often picks follow the balanced system and how far amounts move toward the duration goal.
- **Catch everything up**: everything catches up to whatever you have consumed the most, over all time. Say you watched 44 hours of one show, 10 hours of films and 30 hours of anime. Films and anime come up (the further behind, the more often) with the right amount to close the gap, up to a longest-session limit you set (2 hours by default). Whatever you keep watching raises the bar, so the rest keeps catching up. Settings shows how far behind each category is.

Every system works with **Category Classes** (class first, then category) and with categories that count as one.

## Categories that count as one
Settings → MediaFlow system → **Categories that count as one**: pick two or more categories and they share one turn. MediaFlow balances them together (their minutes pooled), then picks one of them.

## Log from the title's page
A title's page has a **Log** panel:
- **Quick**: an amount with − / + and the quick adders, in the chosen season (titles with seasons) or part (titles logged by parts).
- **Advanced**: also type the progress reached, minutes, a date and a note.

Then tap **Log now** to save it on the spot, or **Add to Logging** to add it to your open Logging form. In Advanced (per unit) logging, the next units are added for you. With no Logging form open, the title goes to Log any title's draft, shared with the website. The full log form is still one tap away.

## Progress bars for every title
In Logging, titles without seasons now get the same progress bar as seasons ("Episode 3 → 5 / 12 (+2)"). Titles with seasons also get a **Total** bar for the whole title under the season's bar.

## Collections keep their order
Fixed: Personal Order and MediaFlow Recommends skipped the first title of a Collection once it had been logged once, and recommended the second one, even while the first was still in progress. Now an unfinished title keeps its turn until it is completed.

## Drag to reorder, always
Personal Order: titles can be dragged into place in every list, with or without Collections.

## Unit and runtime
Edit title: you can now set **Unit** or **Runtime per unit** on its own; there is no need to fill in both. A runtime on its own means "this title's episodes last this long". It is used everywhere logging fills in minutes (Quick, Advanced, Log any title and parts).

## Logging remembers what you collapsed
Collapsed titles in Logging stay collapsed when you open the app again, on every device.

## Faster and lighter
- The task progress card's animation draws at most 30 times a second, and it stops while the app is in the background or the page is hidden. This is much lighter on desktop's high-refresh screens.
- The Dynamic Cover backdrop is decoded small and drawn on its own layer, so it uses less memory and doesn't redo its blur.
- Typing in Logging no longer rebuilds the whole Library list on every change. This helps most with titles logged by parts and on big accounts.
