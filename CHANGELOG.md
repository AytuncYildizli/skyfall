# Changelog

## 0.3.0 — 2026-12-23

- **"This" is what's under the mouse:** point at a button and say "click this" or
  "what does this do?". It works for icons without a visible name and for one of
  several buttons with the same name, and needs no model. A button the app gives no
  name asks before it is clicked. Settings › Pointing turns each off.
- **"Hey Skyfall":** a third way to listen. Only what follows the phrase is a
  request, so talk in the room starts nothing; "stop" and a yes or no to a question
  still work without it. Settings › Voice also lets the name alone be enough, or
  skips the phrase for 10 or 30 seconds after a request. In loud noise it can miss
  the phrase.
- **Coding agents (off by default):** Claude Code and other tools that speak MCP can
  read a window through Skyfall and click, type, press keys and scroll in it. They
  can't approve anything: unless you change it you click Allow for each app, until the
  agent disconnects, and you always confirm risky steps, including buttons like "Allow".
  Terminals, System Settings and password apps are off limits. Settings › Agents
  switches it on, limits it to reading, and has the setup command.
  Reading gives the window from top to bottom, with each text next to its control,
  and can search it and the menus. Each control has an id, and a click goes to that very
  control or nowhere. Agents can also draw with the mouse inside a drawing area, and see
  a picture of a window if you turn that on. After a click that opens a page in Safari or Chrome, the agent
  hears back when the page is there. An agent that presses Return where that can send
  something needs your click. While macOS asks for a password or a permission, agents
  can do nothing. Settings › Agents
  lists the agents that are connected now, where they work and how much they asked for;
  the menu bar menu says so too.
- **Limits for each agent:** Settings › Agents can hold one agent to reading, to certain
  apps, or to a time after which it can do nothing. Limits only narrow what all agents
  may do, and go by the name the agent gives itself.
- **Second opinion on agents' steps:** the model on this Mac looks at clicks, typing and
  web addresses that the rules let through, and has you asked when it is not sure. It
  never approves anything. Settings › Agents turns it off.
- **One Skyfall at a time:** a second copy, also of another version, says that Skyfall
  is already running and quits. Two copies would both listen and click.
- **History says what you confirmed:** a step you approved shows whether it was by click
  or by a yes.
- **Fix:** a program could pass off its own click on Confirm or Allow as a click of the
  mouse. Now only a click that no program sent counts. If a mouse utility or a remote
  desktop sends your clicks, Skyfall says so and you need the mouse or trackpad itself.
- **Fix:** VoiceOver finds the Confirm and Allow buttons. They still need a real click.
- **Fix:** with the typing field open, a page an agent opened could go straight back
  behind the app that was in front before.
- **Fix:** "type amazon.com in the search field and press Return" typed and then
  stopped. A key asked for after another step is now pressed.
- **Fix:** switching to another app while an agent was drawing left the mouse drawing
  over that app. Skyfall now lets go, and draws the rest when you go back.
- **Agents leave your mouse alone:** they press buttons without moving it, where the app
  allows that, and your moving it no longer interrupts them. Drawing, scrolling and some
  clicks still need it: Skyfall waits until you are not using it, puts the pointer back
  afterwards, and lets go when you want it in between. Drawing is about three times as fast.
- **Fix:** pressing Tab was shown as "T".
- **Fix (voice):** saying "stop", "wait" or "cancel" while Skyfall was working was
  usually ignored, because the speech engine writes "Stop." with a full stop. It
  now stops, also for "stop it", "no, stop", "hold on" and "never mind".
- **Menu commands:** saying the exact name of a command in the app's menus, such as
  "export as PDF" or "actual size", chooses it without opening the menu, moving
  the pointer or asking the model. Commands that delete or send still ask first.
- **Correct yourself:** "open Safari, actually open Notes" opens Notes. "No wait",
  "I mean", "sorry" and "scratch that" work too; words to be typed or sent stay as
  spoken. While Skyfall asks or works, "no, click Print instead" drops that and does
  the new thing, which asks for its own confirmation when it needs one.
- **Speak replies:** Skyfall no longer takes its own voice for a request. Saying
  "stop" while it talks still works.
- **Slightly faster voice requests:** planning begins when you fall silent, not
  300 ms later. Requests the model decides start about 0.1 s sooner.
- **Buttons only a screenshot shows:** when the button's name is written on it,
  Skyfall reads it there in under 0.1 s instead of asking the model for 0.8 s.
- **Covered buttons:** when another app's window covers the place to click, Skyfall
  says so instead of clicking that window.
- **Pause and Resume:** Skyfall goes on from what you did in between. A step you did
  yourself is not repeated.
- **Skyfall's cursor:** a pointer with a tag now says what Skyfall is doing, such as
  "Clicking" or "Typing", and "Click New Folder" while it only shows or asks. It
  follows every step of a task, not only the first. Settings › Cursor
  has two other styles (Ring, Glow), a color, a size and whether it glides.
- **Never act in:** Settings › Actions has a list of apps that Skyfall never opens,
  clicks or types in, also with "allow in all apps" and "never ask". It can still
  read them to answer a question.
- **Fix (voice):** voice input turned off in Settings, the menu or the bar was on again
  after a restart. It now stays off. Typing a request still mutes only until then.
- **Microphone:** Settings › Voice picks the microphone and shows its level. While the
  chosen one is not connected, Skyfall uses the system's.
- **Speech language:** Apple SpeechAnalyzer can listen for other languages than
  English. The instant commands and the check for risky buttons still know English only.
- **Speech corrections:** two fields for each, "When Skyfall hears" and "You mean",
  replace the text box that expected lines in a certain form. A correction now
  matches whole words only: one for "no" used to change "now" too.
- **Spoken replies:** choose the voice and the speed, with a preview.
- **History:** the new Privacy tab turns it off, deletes old entries after a time you
  choose, and clears it.
- **Settings › General:** start at login, and whether macOS lets Skyfall use
  Accessibility, Screen Recording and the microphone.

## 0.2.7 — 2026-12-23

- **Fix (closing):** "close this tab please", "close that tab" and "close this
  window" could quit the whole app. They now close the tab or window, and a name
  that is no app ("close this popup") never quits anything.
- **Fix (questions):** "what is this page about?" asked soon after another request
  could click a button, such as one with "Chat" in its name. A question is no
  longer taken as pointing back at the last request.
- **Everyday wording:** commands work with "please", "thanks" or "!" after them.
  "Go to the next tab", "open another tab" and "open a new window" need no model, and
  "press 7, 8, 9" presses all three keys.
- **Answers appear as they are written:** the first words of an answer show after
  about 0.3 s instead of 2 s (M4 Pro, a question about a web page). The whole
  answer takes as long as before.
- **Settings in tabs:** General, Actions, Voice, Models and About replace the one
  long page.
- **Models in Settings:** each model has its own Download, Pause, Resume and Remove.
  A second download waits for the first.
  Remove asks first, and setup no longer calls a removed model installed.
- **Shorter menu:** "Manage downloads…" is gone and "Run onboarding again…" moved to
  Settings › About.
- **Fix (typing):** "Type a request…" puts the cursor in the field right away.

## 0.2.6 — 2026-12-22

- **Fix (confirmations):** a click on Allow Once, Always Allow or Confirm could be
  refused with "hardware input required" while Skyfall was busy.

## 0.2.5 — 2026-12-22

- **Updates:** Skyfall looks for a new version on GitHub when it starts and once
  a day, and offers it in a small window. Update and Relaunch installs it. Settings
  turns the check off; the menu has "Check for Updates…".
- **Never ask:** a new choice under "When Skyfall finds an action" turns off every
  confirmation, also before sending, deleting and buying. It is off by default.

## 0.2.4 — 2026-12-22

- **Live mode is gone; Skyfall asks instead.** The first time it wants to click
  or type in an app, the card asks: Allow Once, Always Allow or Just Show Me.
  Before, it only showed the action unless a switch in Settings was on, and
  Confirm did nothing without it. Sending, deleting and buying still need their
  own confirmation. Settings and the menu bar have "When Skyfall finds an
  action": ask for each app, only show me, or allow in all apps. If you had
  Live mode on, you keep "allow in all apps"; if not, Skyfall now asks.
- **Fix (voice):** after setup downloaded the speech models, the bar kept saying
  they were not installed and voice stayed off until Skyfall was restarted. It
  now starts as soon as they are there, and so does an engine chosen in setup.
- **Fix (spoken replies):** Skyfall said "Done" for an action it had only shown.
- **Setup:** the Download button is always on screen. It sat at the end of the
  scrolling model list; now every step keeps its main button in the bar at the
  bottom, with the download's progress, speed and time left, and says why when
  the button is off. Steps have a Back button and a cleaner layout.

## 0.2.3 — 2026-12-22

- **Fix (voice, Live mode):** saying "no", "nope" or "nah" to a confirmation
  approved the action when it was one that can be undone. Any reply with a no in
  it, such as "yeah, no" or "don't do it", now cancels. Found by @Kimsclub85
  ([#1](https://github.com/PycKamil/skyfall/issues/1)).
- **Confirmations:** Return and ⌘Return in Outlook and Teams need one.
- **Fix:** "the" and helper programs inside other apps are no longer taken for
  an app.
- **Fix (Live mode):** after a click on Confirm, letting go of the button or
  moving the pointer away paused the plan with "you took over". A new click, a
  key or a scroll still pauses it at once, and movement does after 1.5 seconds.
- **Fix:** polite requests ("could you open Safari, please?", "bring up Safari")
  ended in "Which app did you mean?".
- **Fix:** an app is found when its name is heard with a space ("dark line" for
  Darkline) or slightly wrong ("calculater").
- **Confirmations:** "close Safari" and "quit Safari" run without one; the app
  still asks about unsaved work itself. A bare "quit", or a ⌘Q that would land
  in another app than the one named, still asks.
- **Confirmations:** opening an app on the way to a risky step is no longer
  confirmed separately.
- **Confirmations:** a button that changes a default, gives a permission or
  installs something needs one, unless the request asks for that.
- **Fix:** on a screen taller than 900 points, controls low in a window were
  taken for the Dock, so Skyfall asked before clicking them.
- **Fix (voice):** the speech detector grew less sensitive the longer it ran, so
  after a few seconds of quiet the first words of a request, or all of it, were
  lost. It now starts afresh while nobody speaks. Together with more audio
  around each request, wrong words fell from 33 % to 13 % and from 30 % to 15 %
  on two sets of recorded commands (244 in total, 5 s of quiet before each).
- **Fix (voice):** a microphone with three or more channels, or one that is not
  on the first channel, was silent for the speech recognition.
- **Voice:** listening goes on when the input device changes, for example when
  headphones connect.
- **Voice (Apple speech engine):** it knows the names of the installed apps, and
  no longer loses words after the first request.
- **Electron apps and Chrome:** Skyfall now sees the controls inside their
  pages. These apps build that part of the accessibility tree only when asked;
  before, such requests fell through to vision or a question. The first request
  in an app waits about two seconds for it, once per launch of the app. Skyfall
  sets the app back when it quits.
- **Vision:** the screenshot is taken in the app instead of by two command-line
  tools, in about 60 ms instead of about 570 ms. Skyfall's own windows are left
  out of it.
- **Confirmations:** a button (or Return) that agrees to a dialog about
  deleting, replacing, sending or losing something needs one, even when it only
  says "OK".
- **Confirmations:** Return and ⌘Return in a text field of a web page need one
  in every app, since they can send what is in it. Search fields and the address
  bar do not, nor does Return when the request says to press it.
- **Safety:** Skyfall does not click or type while macOS asks for a password or
  a permission, or while the app reads a password in a field that does not say
  so.

## 0.2.2 — 2026-12-22

- **Fix (setup):** Grant… next to Accessibility did nothing when macOS did not
  show its dialog. It now opens the Settings pane in that case, and on every
  further click. macOS 27.3 never shows that dialog to an app like Skyfall.
- **Setup:** the Accessibility step describes the pane this macOS has: "System &
  App Protection Override" from 27.3, "Device Control and Data Access" before.
- **Fix (setup):** on macOS 27.3, access to only some apps no longer counts as
  granted; Skyfall needs access to all of them.
- **Fix:** without the Accessibility permission, Skyfall no longer tries to read
  other apps.
- **Setup:** the last step says that Skyfall starts in preview and only acts
  once Live mode is on.

## 0.2.1 — 2026-12-22

- **Fix (voice):** the first word of a spoken request could be missing from the
  transcript ("Go to Appearance" became "to Appearance"). The start of speech
  no longer depends on the microphone's buffer size, and 200 ms of audio from
  before it is kept.
- **Fix:** a request made within a minute of another one was taken for a
  follow-up even without an "it" or "that one". It clicked the first control
  sharing a word with the request, skipped "Which one did you mean?", and
  reported requests with two parts as done after the first.
- **Fix:** on a page of cards with the button under each name, a request that
  names one of them clicked the button of the card above.
- **Fix (voice):** "open amazon.com" heard without the space opened
  openamazon.com. A well-known site after the verb is now opened, and an
  address that could be read either way is asked about.
- **Questions:** of several controls with one name, saying the name next to
  the one you mean ("the black one") now finishes the request. Before, it was
  taken for a new request.
- **Fix:** the No and Yes buttons under a question did nothing. They now do the
  same as saying it, and only questions that yes or no can answer have them.
  The question stays on the card for 30 seconds instead of 4.
- **Benchmark:** `skyfall bench tasks --after-another` runs every task right
  after another request.

## 0.2.0 — 2026-12-22

- **Whole tasks:** a request the router cannot place in one step ("create a
  note that says …") goes to the step planner instead of ending in a question,
  a request that implies an app goes on after opening it, and the second half
  of "open X and …" is no longer skipped and reported as done.
- **Typing:** text goes into the field the request names, several fields are
  filled in turn, and a mail's recipient and subject are recognized. Without
  such a field Skyfall asks instead of typing into the address bar.
- **Same names:** of several controls with one name, the one in the row the
  request mentions is used; otherwise Skyfall asks which one.
- **Files:** new folders and renames work through the File menu.
- **Switches:** Skyfall reads whether a switch is on and clicks only when it
  has to. The switches of System Settings, which carry no label, are named by
  the text beside them; before, they were not seen at all.
- **Looking further:** what is not in view is looked for with "Load more" or
  by scrolling the list, for up to six steps.
- **Fix:** with System Settings open, "open the Trackpad settings" went to a
  helper process of the current pane and was reported as done.
- **Fix:** "Go to Appearance" no longer opens the App Store.
- **Setup:** Relaunch opens Skyfall again instead of only quitting, Pause stops
  the whole download and Resume picks it up, a finished file is no longer
  thrown away, the progress bar follows the download, and the Prepare step can
  be skipped.
- **Benchmark:** `skyfall bench tasks` runs whole requests through the live
  loop against simulated apps.

## 0.1.1 — 2026-12-21

- **Fix:** the model download failed on a Mac that never had Skyfall ("The
  file “models” couldn't be opened"). The free-space check looked at a folder
  that did not exist yet.

## 0.1.0 — 2026-12-21

First public release. Alpha software, built on nightly LiteRT-LM builds.

- **Cascade:** instant layer (phrase grammar, per-app keymap, app index,
  compound splitting) → eight-route model router → the route's turn, with two
  safety checks (shuffled-tree consistency, target grounding) and vision
  grounding for targets the AX tree does not contain. Preview is the default;
  live mode is an explicit switch, and irreversible actions always ask first.
- **Model backend:** in-process LiteRT-LM Core AI (Gemma 4 E2B, Apple Neural
  Engine decode, GPU vision encoder) behind a dlopen'd C library, one
  dedicated inference thread, persistent engine cache, Ctrl-C-safe shutdown.
- **App:** menu-bar extra with non-activating status bar and answer card,
  settings (threshold, microphone, global shortcuts), onboarding window that
  downloads and verifies the model (`config/models.lock`), light and dark.
- **Voice:** sherpa-onnx (Parakeet TDT 0.6B v3 int8, Silero VAD v5) behind a
  VAD gate, benchmarked against Apple SpeechAnalyzer over 540 locally
  synthesized fixtures (`bench/voice/`).
- **Benchmarks:** `bench everyday` / `bench speed` over fixture trees,
  `scripts/bench_compare.py` → `bench/results/RESULTS.md` against a
  cloud-model desktop agent baseline; `scripts/eval_cascade.sh` 17-task
  evaluation.
- **Release chain:** `config/app.env` identity, pinned runtime dylibs with
  SHA-256 locks, Developer ID signing, notarization, DMG
  (docs/RELEASING.md).
- **Model:** Skyfall now uses its own fine-tune of Gemma 4 E2B,
  `KamilPyc/gemma-4-E2B-skyfall-coreai` (Apache-2.0), downloaded once
  during onboarding (~3.2 GB).
- **Live loop:** a planner that asks the model for the part of the request still open
  replaces re-running the cascade on a history prompt. Finished, stopped and
  no-effect outcomes are reported apart.
- **Settling:** steps wait for notifications to pause and for pages to load.
  Steps without a target no longer walk the tree.
- **Actions:** presses and text inserts use the element that was walked, and
  follow a target that moved when its match is unique.
- **Latency:** instant commands no longer wait for the model to load;
  speculative decisions are on in the app and re-checked against a changed
  screen before use.
- **Large screens:** better ranking of the 51 elements the model sees, and a
  bounded search through the rest.
- **Vision:** an explicit "click the …" the router declines still looks at the
  screen, and a point found that way always needs a confirmation.
- **Lists:** rows of standard Mac lists are read by their text, so they can be
  clicked.
- **Requests in steps:** "do this and then do that" decides the first part by
  itself and plans the rest from the screen.
- **Requirements:** an Apple silicon Mac on macOS 27 or later.
- **Fixes:** the tree cache is kept per app and no longer loses a change that
  arrives during a walk; `FfiModel` is safe for concurrent callers.
