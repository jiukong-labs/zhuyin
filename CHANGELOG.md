# Changelog

All notable changes to Jiukong Zhuyin will be documented in this file.

## [Unreleased]

## [0.1.48] - 2026-12-31

### Fixed

- Stop Shift from switching to Chinese while a password is typed. macOS hides
  key presses from input methods in a password field, so Shift held for a
  capital letter looked like a lone Shift tap: every capital switched Jiukong
  to Chinese and the password came out wrong. Shift still switches under
  Terminal's Secure Keyboard Entry, where the keys do reach Jiukong.

## [0.1.47] - 2026-12-24

### Added

- Add user phrases from pasted text. 「從文字加入…」 in the settings
  window's user-phrase tab takes one phrase per line and looks up every
  character's reading instead of having it typed. A reading comes from a
  known phrase that covers the character, built-in or the user's own, and
  otherwise from the character's most attested reading, counting the
  readings the user picks it under. Every phrase is previewed with a pop-up
  for each character that has several readings; a reading that is only a
  guess is shown in orange, and nothing is stored until the user confirms.

## [0.1.46] - 2026-12-08

### Fixed

- Recognize a lone Shift tap again on macOS 27.2 and later. From that
  release, the system's key counters and last-key times only advance every
  half second, so Jiukong often took a tap for a Shift chord: in VS Code a
  tap the app did not hand over was never recovered, leaving Chinese stuck
  until focus moved, and in any app an ordinary tap occasionally did not
  switch. Jiukong now counts presses from the keys, buttons and modifiers
  actually held every 15 ms. A replay of 15 minutes of real typing found
  every chord still rejected and three dropped taps recovered.
- Restore the previous mode after a password field when macOS selects
  Jiukong English for it directly, not only when it first selects ABC.
  Leaving a Chrome login page for VS Code no longer stays in English until
  Shift is pressed. Jiukong's own switches to English, and Jiukong English
  chosen from the input menu while another app keeps secure input, are left
  alone.

## [0.1.45] - 2026-12-01

### Added

- Offer 「鰟」 and 「鮍」 without the rare-character setting, and add the fish
  name 「鰟鮍」 (ㄆㄤˊ ㄆㄧ) to the lexicon. Reviewed CNS plane 3+ characters
  that belong in ordinary writing are now listed in
  `Data/JiukongCharacters/general-repertoire.tsv`.

## [0.1.44] - 2026-11-30

### Added

- Add 270 reviewed entries from the owner's newer user phrases, such as
  「手臂」, 「前臂」, 「防火牆」 and 「線上」, including 15 owner-requested
  brand and title names; record the review in
  `Data/JiukongPhrases/import-20261130.md`.

### Fixed

- Count a character chosen earlier in the same, still-uncommitted input. Its
  usage count now includes that choice and it moves forward in the candidate
  list right away, instead of only after the whole input is committed. Typing
  「手臂」 and then ㄅㄧˋ again in the same input offers 「臂」 as already used.

## [0.1.43] - 2026-11-24

### Fixed

- Keep password fields inside Jiukong whenever macOS permits it. If a secure
  field displaces Jiukong with ABC, Jiukong now selects its own ASCII-capable
  English mode, remembers the previous mode, and restores it after the field
  ends. A later text context in the same Chrome process also gets a verified
  restore attempt, fixing pages where Chrome kept secure input enabled after
  focus had already left the password field. Password contexts can still
  refuse the non-ASCII mode, and system English remains the fallback if
  Jiukong English itself is refused.

## [0.1.42] - 2026-11-21

### Added

- Add a "更多久空 App" section to the Update settings tab that opens the
  Jiukong Labs website in the default browser.

## [0.1.41] - 2026-11-18

### Changed

- Increase candidate selection-count badge size, weight, and contrast so the
  numbers remain legible against both selected and ordinary candidate cells.

## [0.1.40] - 2026-11-18

### Added

- Add a small candidate-window toggle that shows each character or phrase's
  personal selection count in a badge at the candidate's upper-right corner.

## [0.1.39] - 2026-11-09

### Fixed

- Actually return to Jiukong after leaving Chrome while its password field
  keeps secure input on, which 0.1.38 meant to do but never did. The record
  Jiukong read the app holding secure input from names whatever app is in
  front, so once VS Code came to the front it named VS Code, and Jiukong
  took VS Code for an app with its own password field. Jiukong now reads
  the holder from the I/O Registry, which kept naming Chrome.

## [0.1.38] - 2026-11-09

### Fixed

- Return to Jiukong after a Chrome password field in two cases where ABC
  stayed selected. A page whose password field already had focus, such as a
  router login page, activated Jiukong just after turning secure input on, so
  Jiukong took the switch to ABC for the user's own choice under secure
  input and never brought itself back. And Chrome can keep secure input on
  after the user has moved to another app, so the next app stayed on ABC
  until Chrome let go. Only typing, not an activation, now marks secure input
  as the user's, and only when the app being typed into holds it; and the
  password field counts as ended 0.3 s after another app comes to the front.

## [0.1.37] - 2026-11-07

### Fixed

- With the within-Jiukong Shift style, stop the input menu from staying on
  「久空中文」 after a password field. When macOS did not select the 久空 mode
  at the moment Jiukong restored itself after a Chrome password field,
  Jiukong used 「久空中文」 for the rest of the process: every later password
  field ended on 中, and choosing 「久空中文」 no longer turned into 「久空」.
  Chinese still falls back to 「久空中文」 for that moment, and Jiukong tries
  「久空」 again at a later focus change.

## [0.1.36] - 2026-10-21

### Changed

- Add 112 owner-reviewed food, drink and ordering terms from a restaurant
  menu, such as 「雞胗」「松阪豬」「甜不辣」「杏鮑菇」「柳橙汁」, together with
  the shorter words split out of longer item names. Keep the menu spellings
  「豆干」「平台」「筊白筍」 alongside 「平臺」「茭白筍」, and include the brand
  names 「金車」「伯克」「原萃」「可口可樂」「雪碧」 at the owner's request; record
  the review in `Data/JiukongPhrases/import-20261021.md`.

## [0.1.35] - 2026-10-21

### Fixed

- Keep the cursor indicator and the Shift language HUD off App Store,
  in-app purchase and Apple Pay payment sheets, and off macOS password and
  Touch ID prompts, while they have focus. A payment sheet turns off its pay
  control and Touch ID while another app's window covers it, so pointing at
  the sheet with the indicator on made buying impossible. The indicator
  returns about half a second after focus leaves the sheet, and still
  appears above the input menu everywhere else.

## [0.1.34] - 2026-10-16

### Changed

- Review the owner's newer local user phrases and add 39 correctly spelled
  and read general-use entries, plus 「發怖」 as typed at the owner's request
  (「發布」 stays). Keep uncertain spellings or readings and private names out
  of the public lexicon; record the review in
  `Data/JiukongPhrases/import-20261016.md`.

### Fixed

- Prefer a character that completes one of the user's saved phrases with
  the text already shown in front of it. After the automatic 「測試」, typing
  ㄕˋ now shows 「試」 from the saved 「試試」 instead of the more often chosen
  「是」, so 「測試試看」 no longer comes out as 「測試是看」. The new character
  still stays a single reading, so a following phrase such as 「是否」 can
  replace it as before.

## [0.1.33] - 2026-10-10

### Changed

- Simplify the green phrase-selection hint to the selected text and Shift
  arrows, removing the range/count prefix and the expansion label.
- Review the owner's local user phrases and add 21 correctly spelled and
  read general-use entries. Keep uncertain readings and private names out of
  the public lexicon; record the review in `Data/JiukongPhrases/import-20261010.md`.
- Remove the exact owner-suppressed entries 「字型」「字形」「實做」「導致」
  from the first-party built-in lexicon. The suppressed 「紀錄」 was already
  absent. Preserve the user's local learning database.

## [0.1.32] - 2026-10-07

### Added

- Add a Shift switching style setting. The default still selects Jiukong's
  Chinese or English input mode, so the input menu icon follows Shift. The new
  "switch only within Jiukong (menu icon stays)" style changes language without selecting another
  input source: web-backed apps such as Chrome and VS Code then have no source
  change that could make them stop handing the first keys to the input method,
  and macOS shows no source indicator of its own. The input menu icon stays on
  the mode last chosen from the menu, so the cursor indicator shows the
  language, or a brief 中／A appears when it is off. Choosing a Jiukong mode
  from the input menu still sets the language in either style.

### Changed

- Show the Jiukong mark in the menu bar with the "switch only within Jiukong
  (menu icon stays)" style. That style's menu-bar icon no longer follows
  Shift, so a fixed 中 read as a language indicator even while typing
  English. macOS takes an input mode's icon from the bundle, so the style now
  selects a new 久空 mode that types Chinese like 久空中文 and carries the
  mark as line work, because macOS draws mode icons as monochrome templates.
  The input menu lists it too: macOS neither enables nor selects a mode hidden
  from that menu. Choosing 久空中文 from the input menu with
  this style switches to the 久空 mode, and returning to the default style
  switches back to 中 or A, which that style still shows. If macOS cannot
  select the 久空 mode, Chinese stays on 久空中文.

### Fixed

- Offer phrases that start inside a provisional phrase in the candidate
  chooser. Typing `ㄕˋ ㄨㄟˊ ㄒㄩㄢ` turned `ㄕˋ ㄨㄟˊ` into the provisional
  「視為」, and because a later phrase may not take only part of one, the
  saved 「維萱」 never appeared. Built-in and saved phrases that cross a
  provisional phrase now follow the ordinary multi-reading phrases in the
  chooser; choosing one returns each reading left in front of it to that
  reading's first standalone character, giving 「是維萱」. They never become
  the first candidate, so continued typing still keeps 「室友有沒有」, and
  explicitly chosen phrases are still never split.
- Return to Jiukong after a password field. A password field allows only
  ASCII-capable input sources, so macOS switches to one such as ABC; after a
  Chrome password field lost focus to another app, macOS left ABC selected.
  When a switch away from Jiukong coincides with secure input starting, Jiukong
  is selected again 0.3 s after secure input ends if that source is still
  selected. Switches the user makes, including under Terminal's Secure
  Keyboard Entry, are left alone.
- Keep Shift working after another app activates the input method again during
  an app switch. LINE and Finder can activate and deactivate once more after
  the next app has activated, which left keyboard-state polling without a
  current app, so every Shift tap the focused app still delivered was ignored
  until the next activation. The most recently activated app that has not
  deactivated now takes over, as does any app that delivers an event.
- Stop one Shift tap from switching the language and then immediately back.
  An app delivers each Shift edge after macOS records it, with the press up to
  about 130 ms late; matching now allows that lag instead of treating the
  delivered tap and the polled tap as two taps.
- Keep keys typed during silent-client recovery in Chinese. Keys typed while
  the client briefly sits on the English source are held and replayed once
  Chinese returns, instead of appearing as English letters. Recovery also
  starts 80 ms after the first undelivered key, even while typing continues,
  so fewer keys reach the app as English before it begins; a sample taken
  right after the input method's main thread was blocked waits one more
  sample, because keys the app did deliver may still be queued behind it.
- Record why keyboard-state polling rejects a Shift release, such as a key or
  click during the hold, to diagnose taps that neither path switches.
- Prevent a delayed Shift event pair from undoing a language switch already
  seen by keyboard-state polling. Correlate one unclaimed physical release
  using an unchanged modifier-event counter when both callbacks arrive after
  Shift is up; preserve separate rapid taps and the existing time checks.
- Apply a recovered standalone Shift tap before interpreting the next key,
  so typing immediately after a dropped modifier event uses the requested mode.
- Match Shift gestures by side and both press/release times; keep rapid taps
  independent and let confirmed keyboard-state evidence recover a release
  rejected only because a late callback saw a newer key-down counter.
- Verify silent-client recovery only after Chinese input resumes. Cancel a
  pending return to Chinese when focus or the user's input-source choice changes,
  and preserve recovery attempt limits across the temporary English mode.

## [0.1.31] - 2026-09-16

### Fixed

- Decide a Shift language toggle from the release event itself instead of the
  system's live modifier state, so a quick second tap can no longer make the
  first tap look like a key that never came up and swallow every other switch
  between Chinese and English.

## [0.1.30] - 2026-09-16

### Fixed

- Recover the Shift language toggle when macOS keeps a stale Shift modifier
  state, so a missed Shift release no longer leaves later Shift taps unable to
  switch between Chinese and English.

## [0.1.29] - 2026-09-16

### Fixed

- Keep the custom-reading editor fields at their full height instead of
  collapsing them to horizontal lines in the add and edit sheets.
- Commit in-progress composition in the custom-reading editor before
  validating, so the last typed character is no longer dropped.

## [0.1.28] - 2026-09-16

### Added

- Sync personal custom character readings through iCloud alongside learning
  data, using the existing deployed CloudKit schema and conflict resolution.

### Fixed

- Normalize invisible field-editor characters when validating custom readings.
- Make notification callback captures explicit so custom-reading sync builds
  with the release toolchain.

## [0.1.27] - 2026-09-16

### Added

- Add persistent personal character readings, with a management window for
  adding, editing, and deleting reading aliases without changing built-in
  pronunciations.
- Include custom readings in character candidates and preserve them across
  application restarts.

### Fixed

- Isolate custom-reading persistence across user data locations and avoid
  lock helper conflicts with newer SDKs.

## [0.1.26] - 2026-09-15

### Fixed

- Insert Option digits and letters at a positioned composition caret, like
  punctuation, instead of finishing the composition and adding them at the end.
- Stop listing a removed built-in phrase under 已刪除內建詞 once the built-in
  lexicon no longer carries it, such as 「紀錄 ㄐㄧˋ ㄌㄨˋ」.

## [0.1.25] - 2026-09-15

### Added

- Add 353 reviewed words from the maintainer's own typing to the first-party
  lexicon, bringing it to 5,720 entries. Names, fragments, and punctuation
  habits stay out; typos are added in their correct form, such as 外瀉 → 外洩,
  阻檔 → 阻擋, 蛋白值 → 蛋白質, 延用 → 沿用, and 像簿 → 相簿.

### Removed

- Remove 「紀錄 ㄐㄧˋ ㄌㄨˋ」 from the built-in lexicon; 「記錄」, 「紀錄片」, and
  「會議紀錄」 remain.

### Fixed

- Keep the caret right after a reading typed at a positioned composition caret
  while its candidate is previewed, instead of moving it to the end.
- Keep Left and Right inside an open candidate chooser when earlier readings
  are already composed, instead of closing the chooser to move the caret.

## [0.1.24] - 2026-09-09

### Fixed

- Insert punctuation at the positioned composition caret and keep subsequent
  punctuation and readings at that position.
- Save a selected user phrase without committing the composition. Keep the
  caret after the saved range so remaining text can be revised or saved as
  another phrase; Return without a phrase range commits the composition.
- Preserve the selected phrase and composition when saving fails.

## [0.1.23] - 2026-09-08

### Changed

- Replace the application and input-source icons with the project owner's
  supplied 久空輸入法 artwork, retaining the original PNG and a macOS resource
  generation script.
- Add an opt-in release workflow option to skip tests and dictionary
  reproduction when explicitly authorized; signing and notarization still run.

### Validation

- Tests and installed-input acceptance were skipped at the project owner's
  request for this release.

## [0.1.22] - 2026-09-08

### Fixed

- Allow an automatically accepted provisional phrase to extend into a longer
  exact phrase: typing `ㄒㄧㄥˊ ㄕˋ ㄌㄧˋ` now replaces the provisional
  「形式」 with 「行事曆」. Explicit phrase choices remain hard boundaries,
  and partial overlap remains blocked to preserve 「室友有沒有」.
- Keep phrase lookup readings and covered unit identifiers aligned with the
  same validated suffix, including insertion and revision at a positioned caret.

### Known issues

- Installed GUI acceptance passes 21 of 22 scenarios after correcting the
  homophone scenario's keyboard sequence. `revision-candidate-rows` expects
  「測是」 but produces 「測試」; the same result reproduces on the original
  installed v0.1.21 build with isolated learning data. This difference remains
  unresolved. Both phrase-segmentation regression scenarios pass.

## [0.1.21] - 2026-09-07

### Added

- Integrate the maintainer-provided, ChatGPT-authored expanded phrase pack.
  Review corrected or normalized 378 entries; after deduplication, 2,070
  phrase/reading pairs were added, bringing the first-party lexicon to 5,368
  entries. All 4,377 corrected input entries are represented in the bundled
  dictionary; 14 existing government entries keep their original attribution.
- Record the input file hash and every spelling/reading correction in
  `Data/JiukongPhrases/import-20260907.md` and its correction table. Examples
  include 平安, 晚安, 肚子, 發行, 機制, 回憶, and 紮實.

### Changed

- Rebuild the default dictionary and its first-party phrase evidence. Captured
  selection counts are unchanged; ties can reorder with the expanded lexicon.

## [0.1.20] - 2026-09-07

### Added

- The built-in phrase lexicon grew from 2,137 to 3,298 entries, taking in
  1,161 reviewed everyday words: family and daily life, food and shopping,
  travel and directions, work and study, computing and text input, health and
  weather, feelings, and common requests and replies. Each added reading was
  checked against the pinned CNS11643 character readings and the project's own
  supplemental table, and 216 readings were corrected to the Taiwan reading
  before inclusion — mostly neutral-tone spellings that Taiwan Mandarin keeps
  toned (「朋友」as `ㄆㄥˊ ㄧㄡˇ`, 「上面」as `ㄕㄤˋ ㄇㄧㄢˋ`), plus a
  handful of outright non-Taiwan readings (「廣播」`ㄅㄛˋ` not `ㄅㄛ`,
  「突然」`ㄊㄨˊ` not `ㄊㄨ`, 「理髮」`ㄈㄚˇ` not `ㄈㄚˋ`). One word,
  「幹嗎」, was left out: Taiwan writes it 「幹嘛」and `ㄇㄚˊ` is not an
  attested reading of 嗎.

## [0.1.19] - 2026-09-06

### Changed

- An open candidate chooser now keeps every arrow key. Left and Right move one
  candidate and wrap around the ends of the list; Up and Down move one row,
  wrap between the first and last rows, and land on the last candidate when
  the destination row is too short to hold the current column. The `1`–`9`
  slots still address the highlighted row, so the keys reach every candidate
  by circling in either direction. The chooser is now left only by choosing a
  candidate, by Escape, or with the mouse: Up no longer returns to text
  positioning.
- Revising an existing character opens the same full candidate grid ordinary
  typing opens. Its Down Arrow used to show a single row that a second Down
  expanded, which made the two chooser paths behave differently for no reason.

## [0.1.18] - 2026-09-06

### Fixed

- Checking for updates now always reports the newest release. The settings
  button and the menu item reused a cached offer whenever one was already
  standing, so once a version had been cached the app kept offering exactly
  that version and a release published afterwards stayed invisible — an
  installation two releases behind could only be told about the next one. A
  requested check now re-fetches; the controller still falls back to the
  cached release when the request fails, so an offline Mac keeps its standing
  offer.

## [0.1.17] - 2026-09-06

### Fixed

- The 「正在準備久空輸入法 x.y.z」 window shown while an update downloads no
  longer displays AppKit's raw alert template. It was built as an `NSAlert`
  but ordered on screen without a modal session, and an alert lays its panel
  out only while it runs, so the window carried an unlocalized
  `<Do not show this message again>` checkbox and two title-less buttons while
  its progress bar never appeared. Download progress must stay modeless, so it
  is now a plain panel that shows exactly its own title, message, and a
  running progress bar. Present since 0.1.3.

## [0.1.16] - 2026-09-06

### Changed

- Every row of the expanded revision candidate grid can now be selected with
  Up. Up previously always closed the chooser, so a highlight below the first
  row could only be moved back one cell at a time with Left. It now moves the
  highlight one row up while a row above it remains, and returns to text
  positioning only from the first row; Down still moves one row down. The
  displayed `1`–`9` continue to address the highlighted row, so a number key
  commits from the row just moved to. Escape is unchanged and still returns
  from any row.

## [0.1.15] - 2026-09-05

### Added

- Built-in phrases can now be removed from the candidate window. Every phrase
  candidate carries the inline `×`; removing one records the deletion in the
  user's own database rather than editing the bundled dictionary, so a
  dictionary shipped with a later update cannot bring the phrase back and a
  personal word list keeps converging on what someone actually types. Single
  characters remain non-deletable, since removing one could leave a reading
  with no candidate at all.
- A new 「已刪除內建詞」 settings tab lists every removed built-in phrase and
  restores them one at a time; 「恢復內建詞…」 in the data tab restores all of
  them, and 「清除全部」 does too. Removals synchronize through iCloud as their
  own record kind and travel with a JSON export, so neither another Mac nor a
  restored backup resurrects a deleted phrase.
- A shareable word list. 「匯出詞庫…」 writes a phrase pack one person can hand
  to another: their own phrases and which built-in phrases they removed, with
  no selection counts, timestamps, or pins. The bundled dictionary is not
  copied into a pack — both Macs ship the identical lexicon — so the file
  stays small and the recipient's list matches the sender's. 「匯入詞庫…」
  merges a pack without lowering a count or clearing a pin the recipient set,
  and applying the sender's removals is a separate opt-out.

- 172 reviewed everyday and computing words joined the first-party lexicon,
  which now holds 2,137 entries. They were selected from real first-party
  typing use and reviewed one by one: personal names and mis-segmented
  fragments were excluded, and seven entries were corrected before being added
  (for example 發怖 → 發布 and 檔名's reading ㄉㄤˇ → ㄉㄤˋ).
  The set also adds tone-sandhi readings people actually type, such as
  「一樣 ㄧˊ ㄧㄤˋ」 and 「不是 ㄅㄨˊ ㄕˋ」, which the lexicon previously carried
  only in their base tones.

### Changed

- The user database schema is now version 4. The upgrade adds the removed
  built-in phrase table in place and leaves existing selection counts and user
  phrases untouched.

## [0.1.14] - 2026-09-04

### Fixed

- Backspacing a positioned caret's revised character all the way down to
  nothing no longer leaves every further Backspace silently swallowed; it now
  resumes deleting the reading before it, as usual.

## [0.1.13] - 2026-09-03

### Fixed

- Shift plus a letter now commits the uppercase Latin letter directly instead
  of relying on the client to handle a separately redelivered key event. On
  some clients that redelivery raced the just-finished composition's commit,
  landing the letter away from the caret instead of right after it.
- An already-accepted phrase from the dictionary or the user's own word list
  no longer gets split apart by a later homophone. For example, completing
  「室友」and then typing 「有沒有」stopped turning it into 「室有沒有」— 「友」
  and 「有」share a reading, and continued typing could previously re-segment
  back across the settled phrase and overwrite part of it.

## [0.1.11] - 2026-09-01

### Fixed

- The input method now declares its Chinese and English modes once through
  `ComponentInputModeDict`, preventing System Settings from accumulating
  duplicate 久空中文 or 久空英文 entries.

## [0.1.10] - 2026-09-01

### Fixed

- macOS can now cold-launch the input method server by using the recognized
  `_1_Connection` service-name form. This fixes an input source that appeared
  selected but did not receive keyboard events.
- Installed-input acceptance now proves that keys reached Jiukong through its
  unique Option-ASCII behavior instead of mistaking the cursor indicator for
  the candidate panel.

## [0.1.9] - 2026-09-01

### Fixed

- Ordinary composition now obtains its clause attributes through
  InputMethodKit's `markForStyle` API instead of storing a Carbon highlight
  constant directly as a clause identifier.

## [0.1.8] - 2026-09-01

### Fixed

- Ordinary composition now includes the system converted-text style as a
  fallback for web-backed input fields that ignore the explicit green
  underline attributes.

## [0.1.7] - 2026-08-31

### Fixed

- The installer now stops the cached pre-update input-method process before
  replacing the bundle and once more afterward. This prevents an older
  process from handling the installation's CloudKit cache-reset notification
  and turning off iCloud sync before the updated account check can run.

## [0.1.6] - 2026-08-31

### Added

- Typing `ㄊㄧˋ` now offers 「剔」 as a selectable character candidate.
- Learned characters and phrases in Data settings can be sorted by text,
  pronunciation, selection count, or pinned state.

### Fixed

- Spurious CloudKit account-change notifications after an update or reinstall
  no longer disable sync when the active Apple Account is unchanged; a genuine
  account switch still turns sync off and requires fresh consent.

## [0.1.5] - 2026-08-31

### Added

- User-created phrases can include supported Chinese punctuation while
  preserving the exact reading-to-output mapping.
- Pinned candidates display `★ ×` in the candidate panel; clicking `×`
  removes only the pin and keeps the learned selection count.

### Changed

- Same-reading characters sort by explicit pin, selection count descending,
  recency for equal counts, and finally the built-in deterministic order.
- User-learning schema v3 stores phrase output patterns and migrates existing
  schema v2 phrases without losing readings or usage metadata.

### Changed

- Ordinary marked-text composition now requests a transparent background and
  green underline across applications; explicit phrase selection still uses
  the selected-text highlight.

### Added

- The built-in updater can now download the release package and checksum,
  verify SHA-256, the expected Developer ID Installer team, and Gatekeeper
  acceptance, then open the verified package in macOS Installer. System
  administrator approval remains required for `/Library/Input Methods`.
- The public Installer completion screen now explicitly reminds users to save
  their work, then sign out of macOS and sign back in or restart the Mac after
  every install or update, so the cached input-method process is refreshed.
- A project-owned default selection ranking captured from the maintainer's
  current Jiukong history: 804 character-reading rows (7,066 selections) and
  385 already-present built-in phrase rows (2,277 selections). The checked-in
  source omits private timestamps, pins, identifiers, sync state, and every
  phrase absent from the existing built-in dictionaries; personal learning
  continues to layer on top.
- First-party automatic update checks for complete stable GitHub Releases,
  limited to once per day and surfaced through the input-source menu and
  Update settings pane without sending input or learning data.
- A release-blocking installed input-behavior matrix now covers Option ASCII,
  Shift language round trips, active-composition finalization, candidates,
  revision, punctuation, and phrase selection; CI locks its required manifest.
- Developer ID signing, CloudKit production export, notarization, stapling,
  checksum, and signed installer-package release tooling, including a guarded
  GitHub Actions workflow that uploads only to an existing draft release.
- The application bundle now carries the project license, consolidated
  third-party notices, and the source-verbatim MOE dictionary usage notes.
- Chinese mode now supports Option+A–Z for lowercase ASCII letters and
  Option+Shift+A–Z for uppercase letters, alongside Option+0–9 digits.
- The General settings pane now explains the Option ASCII shortcuts and
  pass-through behavior beside the Shift language-toggle setting.
- Offline-first iCloud CloudKit synchronization for character learning and
  user phrases, including encrypted record fields, deterministic opaque IDs,
  first-launch restoration, persistent offline mutations, deletion
  tombstones, conflict merging, rate-limited refresh, settings status, and a
  manual sync action.
- User-recorded phrase candidates now show a clickable `×` that deletes that
  exact text-and-pronunciation record and refreshes the open candidate panel.
  The delete control is visually separated from the phrase; built-in phrases
  and individual characters remain non-deletable there.
- Native macOS InputMethodKit application skeleton.
- Local build, test, install, registration, and uninstall workflow.
- Milestone 1 architecture and installation documentation.
- Complete Taiwan standard Zhuyin physical-key mapping.
- Structured Bopomofo initial, medial, final, tone, and syllable parsing.
- Inline marked-text composition with tone and Enter commit behavior.
- Backspace, Escape, lifecycle finalization, and safe pass-through handling.
- Milestone 2 architecture, usage, and verification documentation.
- Reproducible CNS11643 DictionaryBuilder with pinned source hashes and provenance.
- Versioned read-only SQLite dictionary with pronunciation and reverse-character indexes.
- Strict first-party phrase TSV validation and exact pronunciation-sequence index.
- Original starter phrase lexicon, including continuous conversion of `ㄘㄜˋ ㄕˋ` to「測試」.
- A manually authored 815-entry everyday phrase foundation covering
  conversation, time, people, daily life, travel, work, learning, computing,
  descriptions, health, and weather, with pinned CNS character-reading checks.
- Base single-character candidates through the native InputMethodKit candidate panel.
- Candidate selection, cancellation, lifecycle finalization, and raw-Bopomofo fallback.
- Milestone 3 dictionary, licensing, architecture, and verification documentation.
- Custom nonactivating candidate window with compact and 27-item expanded views.
- Centralized candidate commands for grid navigation, paging, number selection, confirmation, cancellation, and editing.
- Scrollable candidate presentation with caret-relative, screen-aware boundary placement.
- Candidate Backspace restoration and Milestone 4 architecture and verification documentation.
- Token-guarded single-panel ownership across clients and deterministic finalization on input-source changes.
- Standalone left/right Shift detection with chord rejection and process-wide Chinese/English mode.
- Direct English-mode event pass-through and a token-guarded, click-through transient mode HUD.
- Explicit InputMethodKit modifier and client mouse-event handling with composition-safe finalization.
- Milestone 5 architecture, verification, and installed TextEdit acceptance documentation.
- Versioned private SQLite storage for per-reading character counts, recency, and pins.
- Centralized deterministic candidate ranking with logarithmic learning and seven-day recency decay.
- Typed immutable candidate snapshots and explicit commit-reason learning across keyboard, mouse, and lifecycle paths.
- Safe base-order fallback, atomic concurrent updates, schema/file validation, and Milestone 6 verification documentation.
- Multi-character marked composition with UTF-16-safe Shift range selection and buffer editing.
- Exact, longest-suffix user-phrase creation and conversion without reading committed client text.
- SQLite schema v2 phrase storage with ordered readings and lossless Milestone 6 migration.
- Deferred character and phrase learning that records only content surviving the final client commit.
- Milestone 7 composition-buffer, phrase-storage, and verification documentation.
- Persistent preferences with per-field fallback and a process-wide cached controller.
- Selectable left/right/both/disabled Shift language switching.
- Automatic-learning switch that stops new counting without discarding existing ranking data.
- Atomic clearing of character learning, user phrases, or all local user data.
- Traditional Chinese settings window opened from the macOS input menu.
- Searchable character and phrase management lists with per-entry pinning and deletion.
- Versioned JSON export and idempotent, transactional import of local user data.
- Milestone 8 preferences, settings, management, and verification documentation.
- Full-width Chinese punctuation on Shift plus the three keys the Zhuyin arrangement leaves free.
- Reading-free punctuation units that never join a user phrase or a phrase lookup.
- Milestone 9 punctuation and verification documentation.
- Selectable 倚天傳統 and IBM Bopomofo arrangements beside the standard one.
- Live arrangement switching that finalizes the composition before rebuilding the session.
- Milestone 10 arrangement and verification documentation.
- GitHub Actions workflow running tests, a universal Release build, and dictionary reproducibility.
- Source-membership check that fails when a Swift file is missing from the checked-in Xcode project.
- Repeatable installed-acceptance harness that drives the installed bundle and proves which input method composed the text.
- Optional cursor-following mode indicator with placement, tracking, size, Caps Lock badge, and per-mode text and color, ported from the lang-cursor utility.
- Milestone 11 cursor-indicator and verification documentation.
- Permanent original-implementation policy for product code, algorithms, UI,
  database formats, and the first-party phrase lexicon, with closed,
  documented exceptions for platform/tooling, official CNS11643 data, MOE
  standard character tables, and the pinned MOE four-character phrase data.
- Plain Left/Right revision across uncommitted reading units, with exact
  same-reading character replacement and UTF-16-safe inline focus.
- Original exact phrases for `測試中請稍後` and its useful suffixes, plus
  installed acceptance coverage for uninterrupted six-syllable conversion.
- Text-aware candidate cells that keep long phrase candidates fully visible.
- Explicit Left/Right revision feedback through a collapsed text caret; the
  positioning stage is windowless and sends transparent marked-text styling.
- Two-stage revision controls: Left/Right first position a persistent caret,
  Down opens candidates for the character immediately before it, Left/Right
  then move the candidate highlight, and Up or Escape returns without moving
  or expanding that caret into a text selection.
- A character selected and committed once now becomes the first same-reading
  character candidate on the next lookup; the latest choice wins while manual
  pins retain their explicit highest priority.
- Revision candidate numbers 1-9 become explicit selections only after Down
  opens the panel, so hidden positioning never selects an unseen candidate.
- Revision Backspace now restores the character immediately before the focus
  and deletes its tone, final, medial, and initial components one press at a
  time; forward Delete does the same to the character immediately after the
  caret. Revision focus now uses the client's blinking caret without a colored
  character background or underline.
- Standalone Shift detection now also checks WindowServer's key-down counter,
  so clients that deliver Shift-up before the modified key cannot turn
  `Shift+9` into a language toggle and Chinese full-width parenthesis.
- Ordinary conversion now previews the first candidate inline without opening
  a window. Down explicitly opens the expanded chooser; only then do 1-9 and
  navigation keys select candidates, removing the number/Bopomofo ambiguity.
- Chinese and English are first-class macOS input modes with original color
  icons showing red `中` and blue `A` when selected from the input menu.
- Shift-Left and Shift-Right can now start phrase selection from the currently
  located reading and extend the matching left or right edge; revision locating
  no longer consumes those gestures without feedback.
- Phrase selection now draws its exact range itself and gives clients a
  collapsed marked-text caret, preventing web-backed fields from displaying a
  two-character phrase range as a full-composition selection.
- A persistent, nonactivating phrase-range status now shows the exact selected
  text and length after every Shift-arrow, including in clients that ignore
  marked-text colors entirely.
- Backspace and forward Delete now edit the readings on the left and right of
  the explicitly located revision caret, or remove an active phrase range,
  before candidate-window routing.

### Changed

- Disabling iCloud sync now cancels in-flight CloudKit operations without
  clearing pending local mutations. Changing the active Apple Account also
  turns sync off until the user explicitly enables it again.
- CI now overrides development-team and entitlement settings for reproducible
  ad-hoc builds, and temporary `/tmp` diagnostics now use privacy-protected
  unified logging.
- Standalone Shift updates the persistent cursor indicator without showing a
  second short-lived boxed `中` or `A` HUD.
- Down Arrow at a revision caret positioned before the first composition
  character now opens candidates for that first character; other caret
  positions continue to target the reading immediately to the left.
- Candidate anchors reject the corner-band and far-outside-screen rectangles
  returned by some web-backed editors. Placement also tries the modern
  visible-selection rect, preserves a valid caret captured before marked text
  begins, and remembers the client's last click before falling back to the
  current mouse position.
- Duplicate Shift-down modifier events from web-backed editors no longer
  imitate a Shift release or switch languages before the key is released.
- Positioned Shift-arrow phrase selection now treats the caret as a true text
  boundary, so Shift-Left selects readings before it and Shift-Right selects
  readings after it.
- Default character candidates now use exact character-reading attestations
  from Jiukong's manually authored phrase lexicon within each commonness tier;
  government-sourced phrase data is excluded and CNS order remains the final
  fallback.
- Rare `食／ㄧˋ` and `射／ㄧˋ` readings are reviewed per-reading overrides,
  without changing their everyday pronunciations.
- Standalone Shift now changes language inside Jiukong and presents its own
  cursor-matched red `中`／blue `A` HUD beside the pointer, avoiding both
  macOS's fixed `ABC` overlay and invalid client coordinates at screen edges.
- Windowless candidate preview yields the number row to the next syllable,
  allowing uninterrupted composition across readings that begin on a number
  key; pressing Down makes all displayed `1`–`9` slots explicit selections.
- Return accepts a windowless preview and submits the whole composition in one
  keystroke; Space accepts the first candidate without submitting the buffer.
- Runtime dictionary schema 2 adds first-party exact phrase entries without an
  imported corpus or frequency score.

### Fixed

- Manual iCloud synchronization now preempts a stalled automatic attempt,
  permits cellular-network access, uses user-initiated CloudKit operations,
  and reports a clear timeout after one retry instead of waiting indefinitely.
- Left and Right now stop at both sides of punctuation inside an uncommitted
  composition instead of skipping the mark while positioning the revision
  caret.
