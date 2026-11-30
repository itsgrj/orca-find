# OrcaFind — working rules

## UI quality: look before you say it's done

Coding agents write layouts without seeing them, so they only get the normal case right. These rules make
looking a required step. They apply to every change that touches what's on screen.

### 1. Design stage (Paper mockups)
Design happens in Paper.design (not Figma, which is now an old archive). The file is "OrcaFind — Design
System & App" (`01M8F7P51BAM3YNC8K82NV0VSK`): Foundations, Components, Patterns, then Screens (Light, Dark,
Smallest window) and Edge cases. Two Paper rules that change how you work:
- **Copies don't update.** A screen's folder, button or card is a copy of the Components page, not a
  linked instance. Change the component first, then find and update every screen that uses it.
- **Dark mode is its own set of colours.** Each colour token has a `--color-dark-*` twin; a dark screen is a
  copy of the light one with every token swapped (SVG strokes are set on the paths themselves).

Every new or changed screen gets, next to the normal frame:
- **Long**: the longest realistic title, name, note and link (use the strings in `StressSnapshots.Nasty`).
- **Empty**: no data at all, and the one-item case.
- **Lots**: many items or tags, so it has to scroll; show what it looks like scrolled to the bottom.
- **Smallest window**: 1080 × 720 (the window's minimum).
- **Dark mode**.
For every piece of text, the design says what happens when it's too long: wrap, cut short with "…",
or the box grows. "It won't be that long" is not an answer.

### 2. Build stage
- After the change, run `tools/ui-check.sh --only <screen prefixes>` (or the whole thing, ~6 min).
  It builds a separate copy of the app, a fake home full of nasty files and scratch captures, and takes
  screenshots off screen. It never touches the real app, settings, index or captures, and sends no
  keystrokes. Then compare against the approved set: `build/ui-check/report/report.html`.
- **Open the screenshots and look at them**: `build/ui-check/sheets/` has overview pages (6 screens each).
  A passing compare only means nothing moved; it doesn't mean it looks right.
- Go through the checklist below for every screen you touched.
- When the change is intended and looks right, run `tools/ui-check.sh --approve`.
- New screen or state? Add it to `Sources/OrcaFind/App/StressSnapshots.swift`, in normal size,
  smallest size, dark where it matters, and scrolled to the end when it scrolls.
- Fix problems in the shared piece (DS.swift, the shared boxes, cards and chips), not just on one screen.

### 2b. Design and app still match (Paper drift check)
Because Paper copies don't update, a design screen can quietly fall behind the app (or the other way round).
After a change to a component, or before a design review, run the drift check:
1. Export every screen on pages 10 (Light), 11 (Dark) and 12 (Smallest window) through the Paper connection
   as PNG at 1x, one page at a time. Paper saves exports into ~/Downloads, which OrcaFind watches, so move
   each batch straight away into `build/paper-check/paper/<page name>/` (never leave them in Downloads).
2. Run `tools/paper-check.sh`. It photographs the app's normal screens with the same safe test copy and puts
   each design screen next to its app screen: `build/paper-check/index.html`.
3. Look through the pairs for layout, spacing, colour and wording drift (sample content differs on purpose).
   Fix whichever side is wrong, and tell the user which Paper screens were updated.
New Paper screen? Pair it in `tools/paper-check/pairs.json` (the report lists unpaired screens).

### 3. Every screenshot the user sends of a problem
Fix it, then add that exact case to `StressSnapshots` (data in `Nasty`, or a new shot), so it can't
come back quietly.

### Checklist (every screen touched)
1. Very long text: wraps or gets cut short on purpose; never overlaps, never pushes buttons off.
2. Text with no spaces (long file names, links): breaks or truncates, doesn't widen the layout.
3. Empty, one item, and lots of items all look intended.
4. Scrolls when content is taller than the space, and nothing important scrolls out of sight
   (titles, headers and main actions stay visible). Look at the scrolled-to-the-end shot.
5. Smallest window (1080 × 720): nothing cut off, no button labels squashed into "Revi…".
6. Rows of chips or filters: wrap, or fade/scroll on purpose; never chopped in half by an edge or a button.
7. Dark mode: every text readable, no leftover light colours.
8. Pictures of odd shapes (very tall, very wide, tiny): shown sensibly, never stretched or blown up.
9. You can tell what's clickable.
10. Non-English text and emoji (Japanese, Tamil, Arabic) display and don't break alignment.

### Known gaps of the screenshot check
- Shows layout, not feel: lag, animation and hover need a screen recording or the real app.
- Two runs with no code change differ in about 1 of 94 screens: "hours ago" labels move with the real
  clock, and Tidy's disk-usage line reads the real disk. The compare report shows where; check that's all it is.
- Fake dates are anchored to 2 AM today, so the first run after midnight differs from the day before.
