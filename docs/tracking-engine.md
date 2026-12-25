# Recitation tracking engine

## Requirements
**Tracking**
- A cursor points at the next expected word. A word is revealed only when recited correctly; then the cursor advances by one.
- A wrong expected word is flagged instantly and the cursor doesn't advance. The user must correct it.
- No lookahead: skipped words reveal nothing.
- **Restarting a word is not a mistake.** If the user says the first letters of the expected word correctly, stops, and says the word again, nothing is flagged (see Fragments).

**Session boundary**
- The session starts at the ayah the user begins from. Backtracking is allowed back to that ayah, never before it, even if the audio matches earlier text.
- Repeating revealed words is harmless: no errors, no double reveals.

**Two layers**
- Committed state is immutable; mistakes there are permanent.
- Live tail: on every ASR update, discard the tail and replay from the committed cursor over the unstable words. The UI renders committed + tail, so errors show instantly and vanish if the ASR corrects itself.
- Sticky positives: a revealed word stays revealed even if a later revision changes it.
- Promotion to committed: when the ASR marks words final, or when a window handover makes earlier audio final.

**Timeline**
- One clock: absolute samples (16 kHz) since record was pressed. Absolute word time = window position + relative time.
- On handover, words ending before the new window's start are final.
- Dedupe the overlap: ignore new-window words starting before the committed end (with tolerance).

**Matching**
- Normalise script differences; tashkeel matters, including the final harakah. The only exception is waqf.

**Waqf**
- Silence detection on raw audio by energy: adaptive floor (rolling low percentile) + margin, hysteresis, minimum duration ~100 ms, so qalqalah and stop-consonant closures don't count.
- At a stop word: ignore a missing final harakah (a different explicit vowel is still wrong), accept tanween fath → alef, tanween damm/kasr → sukun, ta marbuta → ha. Otherwise check the final harakah strictly.
- Store the stop label by word index so it survives revisions.
- While the last tail word has no silence after it yet, judge provisionally and re-judge.

### Decisions
| Topic | Decision |
|---|---|
| ASR | Port tier0 to Swift with the epoch-2 model; replaces `RollingStreamingASR` |
| Word timing | Ordering + energy only. The model has no timestamp tokens. No DTW |
| Start | Auto-detect from the first words over the whole Quran. Identical passages: keep listening, never guess |
| Mid-ayah start | Bound = start of that ayah; the head words before the first recited word are shown |
| Non-expected word | Not the expected word, not a repeat inside [bound, cursor), not a fragment → red underline on the expected word. Includes skips and run-ups before the bound |
| Letters | Exact after normalisation, plus a whitelist of forgiven confusions that starts empty and is filled from logged data |
| Hamza | Hamza + vowel, seat ignored (أَ ≠ إِ, سُئِلَ = سُءِلَ). If the vowel is missing on either side, the seat decides |
| ى / ا / ي endings | ى ≡ ا when pronounced alif; ى ≡ ي when pronounced ya; the model swaps them |
| ASR noise | Drop words with min token p < `minWordConfidence` (live: 0.30). Why: a real word scored 0.349; a 0.35 cut dropped it and the next word read as a skip. On ep3 (the app model) the user's two recordings have no word in [0.30, 0.35), so ep3 is unaffected there; the lower value is kept as harmless and pinned by a test |
| Mistake stats | One per word; every wrong attempt logged |
| Display | Record → all word glyphs masked (ayah markers, frames stay). Lock → turn to the start page, unmask before the bound. Mistake → red underline, text hidden. Revealed after a committed mistake → red text |
| Stop pressed | Commit the tail (last word = stop), unmask all, keep red words; bar shows accuracy + mistake count |
| Cut on purpose | DTW; promotion after N updates / T ms; tap-a-red-word popover; `صدق الله العظيم` handling; spelling-pair table; stop dot in the UI |
| Code | `Quran/Tracking/` in the app target, Foundation only, no UI or audio imports |

## Architecture
```
MicrophoneCapture ─samples─┬─► SilenceDetector ─SilenceEvent──┐
                           └─► Tier0ASR       ─ASRUpdate──────┤
                                                              ▼
                                    RecitationTracker (pure, deterministic)
                                                              │ snapshot
                       RecitationSession ─► MainActor ─► page JS + page turn + bar
```
Tracker inputs: `asr(_:)`, `silence(_:)`, `clock(_:)`, `end()`. Output: `snapshot`. The same events always give the same snapshot.

## Data
```swift
typealias Sample = Int
struct ASRWord { text: String; start: Sample; end: Sample; confidence: Float }
struct ASRUpdate {
  windowID: Int; windowStart: Sample
  final: [ASRWord]       // only words newly final since the previous update, never re-sent
  tentative: [ASRWord]   // the whole current unstable tail
}
// windowID changing = handover; no separate event type
struct SilenceEvent { start: Sample; end: Sample? }   // end nil while still silent (already >= minSilence)
enum WordStatus { hidden, shown, pending, correct, correctAfterMistake, mistakeLive, mistakeCommitted }

struct State {                 // committed = one State; live = a copy replayed on every update
  bound: Int; cursor: Int; repeatPtr: Int?
  revealed: Set<Int>; mistakeWords: Set<Int>; attempts: [(flat, heard, start, end)]
  endSample: Sample            // end of last committed word
  lastCommitted: ASRWord?
  sticky: [Int: Int]           // ASR word ordinal → flat index it revealed
}
Tracker: phase (.locating | .tracking | .finished), committed: State, tail: [ASRWord], live: State,
         lockBuffer: [ASRWord], committedOrdinal: Int, silences: [SilenceEvent],
         stopLabel: [Int: Bool], lastWindow: (id, start), now: Sample
```
- **Word times** are decode positions, not true audio times. `start` = audio position at which the word's first token was decoded; `end` = same for its last token. They are quantised to 300 ms, and two adjacent words can have equal times.
- **Ordinal** = the running count of ASR words: `committedOrdinal + index in tail`, counted before the confidence filter so a flipping confidence doesn't shift it.
- **Sticky uses ordinals, not time overlap**, because equal times would make the next word look like the revealed one.

**Config defaults**: `minSilenceMs` 100, `stopTolMs` 150, floor percentile 10 over 5 s, floor clamp −75 dB, enter +6 dB, exit +9 dB, `dedupeTolMs` 120, `lockMinWords` 3, `minWordConfidence` default 0 (live config 0.30, `stopTolMs` 450, `holdLastRed`), whitelist empty.

## Matching
**Normalisation** (both sides): strip tatweel and U+06D6–U+06ED; ٱ → ا; dagger alef dropped after ى, otherwise → ا. Hamza and ending rules as in Decisions. ى/ا counts as alif sound after fatha; ي counts as ya sound after kasra or as a long ī. Add other folds only when logged diffs show the need.

**Marks**: fatha, damma, kasra, sukun, shadda, three tanween. No mark ≡ sukun on non-final letters. Shadda must match. Canonicalise mark order inside a cluster (shadda + vowel in either order is the same).

**`compare(heard, ref, mode)`** passes if it passes against either the plain or the alt reference:
- Wrong letters → mistake. Wrong marks on a non-final letter → mistake.
- Final letter:
  - `.connected`: exact.
  - `.stop`: ignore a missing final mark (another explicit vowel is a mistake); accept tanween fath → ا (including هُدًى → هُدَى/هُدَا), tanween damm/kasr → sukun or none, ة → ه.
  - `.provisionalEnd`: passes connected → correct; passes only as stop → `pending`; otherwise mistake.

**Fragments — `isFragment(w, ref)`**: `w` is a shorter letter-prefix of `ref`, all its marks match, and its last letter has `ref`'s mark, no mark, or sukun (a cut-off word often ends that way).
- `«خَلْ»` then `«خَلَقَ»` → no red.
- `«خَلِ»` (wrong vowel) → normal mistake.
- `«خَلْ»` then the next word, never finishing → that next word is a skip, so red on `«خَلَقَ»`.
- The ASR streams letter by letter, so the growing last tail word is usually a fragment. This rule also stops red flashes on it.

**`step(&s, w, ordinal, following, stop, isLast)`**, first match wins:
```
1. repeat run active and repeatPtr < cursor:
     sameLetters(w, ref[repeatPtr]) → repeatPtr += 1; done
     isFragment(w, ref[repeatPtr])  → done
2. compare(w, ref[cursor], mode(stop || stopLabel[cursor], isLast)):
     correct → reveal (correctAfterMistake if in mistakeWords); sticky[ordinal] = cursor; cursor += 1; repeatPtr = nil; done
     pending → status pending; done
3. sticky[ordinal] exists → done                     // sticky positive: a revision of a revealed word is never a mistake,
                                                     // except a wrong start (6) or a final vowel the finished word clearly has
4. merge: compare(w, ref[c]+ref[c+1]) correct → reveal both, done   (one wrong part → red on the first wrong part)
5. split: compare(w+following[0], ref[c]) correct → reveal, consume 2
6. glued restart: w = fragment + ref[c] with no space → judge the ref[c] part as in 2
     other letters before ref[c] (لَهُوَ for هُوَ) → red, and counted as said
7. isFragment(w, ref[cursor]) → done                 // restart, no red, no attempt logged
8. isFragment(w, ref[j]) for some j in [bound, cursor) → done   // starting a repeat, no red
9. repeat start: sameLetters(w, ref[j]), j in [bound, cursor), longest run of following words, latest j → repeatPtr = j+1; done
10. w + following = isti'adha or basmala → consume; done
11. red on cursor; log attempt (committed path: mistakeWords.insert)
```
The committed cursor also advances past sticky-revealed words once their ordinals are committed.

### Strictness levels (#43)
`TrackerConfig.strictness` (`StrictnessLevel`), set per session from Settings > Recitation; default `strict`.
- **`strict`**: everything above, unchanged. A wrong word is red on the cursor and the cursor waits there; the next word stays hidden.
- **`standard`**: step 11 (and the wrong part of a merge) still marks the cursor word red and logs the attempt, but then the cursor moves on to the next word (`State.lastRed` remembers it). The user may ignore the warning. The red word stays in `mistakeWords`, so it counts in accuracy and the mistake list, and "I said it right" works on it as before.

What a token does in `standard`, in step order (all other steps are shared with strict):
```
2.  matches the cursor word → correct, as in strict
6.  glued restart: a wrong start glued to the cursor word reds it and counts it said (cursor moves on)
7b. retry of lastRed (the word just passed over): the token, or the token after a stray prefix, judges correct against
    ref[lastRed] → that word is revealed (correctAfterMistake), the cursor does not move. Runs before the repeat
    steps, or the retry would read as the start of a repeat. A prefix that is itself one of the next 3 words is not stray.
8-9. repeats, 7 fragments: unchanged, so a growing word or a re-read passage is never red
10b. token matches ref[cursor+1] → one skipped word: cursor word red, heard word revealed, cursor on cursor+2.
     Matches ref[cursor+2] or ref[cursor+3] → two or three skipped words, red each, but only when the next token is the
     word after it (one token is too weak for a common word). Further ahead is never taken
11. anything else → red on the cursor word, cursor + 1
```
No cascade: the cursor moves only by an utterance token that the recogniser committed as a different word (a last word still being decoded waits as `pending`, as in strict), at most one word per token, and the right word said next lands on the new cursor. Soft-letter drops (final م) cost one red and no more. Skipping four or more words reads as wrong words, one red per token, until a token matches the cursor word or one of the next three again.

## Update loop
```
asr(u):
  if u.windowID != lastWindow.id:
      promote tail words with end < u.windowStart; lastWindow = (u.windowID, u.windowStart)
  words = u.final + u.tentative, dropping any word that:
      starts before committed.endSample - dedupeTol, or
      equals lastCommitted (same text + start), or
      is a first word that is a letter fragment of lastCommitted and overlaps it in time, or
      has confidence < minWordConfidence
  finals = longest prefix of words that are in u.final and stopDecidable
  if locating: lockBuffer += finals; scan(lockBuffer + rest); return
  for w in finals: step(&committed, ..., isStop(w), false); committedOrdinal += 1
  tail = rest; replay()

replay():
  live = committed
  for (i, w) in tail: step(&live, ..., isStop(w), i == last)
  live reveals → committed.revealed + sticky (they stay); live reds → mistakeLive only
  set stopLabel[flat] for words judged with stop evidence

silence(e): upsert; replay(); retry promotion
clock(t):   now = t; pending past the deadline with no silence → judge connected via replay
end():      last tail word counts as a stop; promote all; phase = finished

isStop(word i) = some silence s, length >= minSilence (s.end nil → now), with
                 word[i].start <= s.end and (no next word or word[i+1].start > s.end)
                 // a word first decoded after speech resumed can't belong before the silence
stopDecidable(i) = next word exists || isStop(i) || now > word[i].end + stopTol + minSilence
```
Known weakness, accepted: a very short word first decoded after a very short silence gets the silence credited to the previous word. A silence inside a word (qalqalah ≥ 100 ms) makes that word's ending lenient; that fails in the harmless direction.

**Locator `scan`**
- Compare normalised letters against `flatWords` in a linear scan (77k words, no index).
- Lock when the last k ≥ 3 words match exactly one location. Skip a leading isti'adha/basmala. A last tail word that is only a prefix doesn't count yet.
- Multiple hits → keep waiting. Example: 41:45 equals 11:110 and only resolves at the next ayah; 55:13 resolves at the next distinct ayah.
- A fragment inside the buffer breaks a run; later words still lock.
- On lock, walk back through the buffer matching ref backwards, skipping fragments, to find the first recited word. Bound = that word's ayah start; the head words before it are `shown`; replay the matched buffer through `step`.

**Silence detector**
- 25 ms frames, 10 ms hop, dBFS. Floor = 10th percentile of the last 5 s, clamped ≥ −75 dB.
- Enter below floor + 6 dB, exit above floor + 9 dB.
- Emit once it has lasted ≥ 100 ms, with start backdated to the first quiet frame; update when it ends.
- Takes `[Float]` + absolute start. Write it from scratch; don't reuse `RollingStreamingASR.analyze`.

## Tier0 port (`Quran/ASR/Tier0ASR.swift`)
- The vendored `libwhisper-all.a` already has every C call needed (`whisper_set_mel`, `whisper_encode_stream`, `whisper_decode_logits_from`, `whisper_get_logits`). No rebuild is needed.
- Use two model instances: live + shadow.
- Keep from tier0: shadow at 15 s, spot in [now−11, now−6] s, teacher-forced join with `<|startofprev|>` prompt (32 tokens), accept ≥ 0.85, hard cut 26 s, 400 ms noise lead-in, final rule (unchanged ≥ 2 blocks and not the last 2 tokens, cut back to a word start).
- **Times**: tier0's `born[i]` is the block count when token i last changed, on the window's clock, and `cut` re-clocks adopted tokens. Absolute time = `window.origin + born * 4800`, where `origin = start − lead-in`, so the lead-in is already accounted for. Send word `start` from the first token's born and `end` from the last token's.
- **Confidence**: min token softmax p across the word, computed from the logits row used to pick the token.
- **Output**: `final` = words that became final since the last update (including words closed by a cut); `tentative` = the rest; `windowID`/`windowStart` from the current window.

## UI
- Glyphs are `<g id="md-word-NNN" data-surah data-aya …>` inside a hidden `.source` copy of the SVG, rendered through `<use href="#md-page-inner">`. Edits to source elements propagate to the rendered copy. Ids are unique per page only.
- Add JS `setWordStates(map)` on `MushafPageView`, called after load and on change; reapply on `didFinish` for pages that mount later.
- Per-page flats: `QuranDatabase.flatIndicesByPage`. Glyph ids: `slot(atFlatIndex:).svgElementIds`. Stop marks (`waqfSvgElementIds`) follow their word's mask, with no underline; ayah markers, juz stars and sajda marks stay visible.

| State | Rendering |
|---|---|
| locating | every word masked (`opacity: 0`) on all mounted pages |
| flat < bound, or `shown` | visible |
| `hidden`, `pending` | masked |
| `correct` | visible |
| `correctAfterMistake` | visible, red fill |
| `currentWord` (last word revealed by reciting, or where a repeat has got to) | visible, gold fill |
| `mistakeLive`, `mistakeCommitted` | masked + red underline: a `<rect>` appended to the word's parent line group, from the word's `getBBox()` for x and width, at the bottom of the line's bbox so all underlines in a line sit level (after `__spaceLines` has run) |
| finished | all visible; words in `mistakeWords` red |

- A fused glyph (several flat words sharing ids) reveals once all of its words are revealed; underline it if any is red.
- Page follow: `ContentView` turns to the cursor's `slot.page`.
- Bar: accuracy = clean revealed words / attempted words; mistake count = `mistakeWords.count`. Words shown by the hint key (H, #44: `RecitationTracker.hint`) sit in a set of their own, unioned into the snapshot's `mistakeWords` only, so they count as mistakes (status `hinted`, drawn plum, saved as `MistakeType.revealed`) while matching never sees them. Colour the stats however the bar already looks; no new design.
- Check the red fill in the real app: glyph paths may carry their own fill.

## Edge cases
- **Long silence**: floor clamp, one open SilenceEvent, confidence filter against invented words.
- **Ayah/page boundaries**: flat index runs across ayahs and surahs; the cursor's slot page drives page turns; a basmala at a surah start is preamble.
- **Identical words nearby**: expected word first, then repeat-run alignment, then ordinal-anchored sticky.
- **Handover mid-word**: time dedupe plus dropping a first-word fragment.
- **Before bound**: never revealed or used as a repeat; red on the cursor word.

## How it works (explained like you're 5)
- **The game.** Every word has a sticker on it. Say the next word right and its sticker comes off. A finger (the cursor) points at the next sticker.
- **Starting.** The helper listens to your first 3 words, finds the only place in the Quran they fit, turns to that page and puts its finger there. If you started mid-ayah, the words before where you began just show.
- **Wrong word.** The finger is on «خَلَقَ» and you say «خَلَقُ»: a red line appears under the covered word, and the sticker stays on so you have to remember it. Say it right and the sticker comes off, but the word stays red so you remember the slip. Skipping ahead also puts the red line on the word you skipped.
- **Starting a word over.** You say «خَلْ», stop, then say «خَلَقَ». That isn't a mistake, you just started again. The helper only minds if the letters you said were wrong, or if you never finish the word and move on.
- **The ear changes its mind.** The ear's guesses are written in pencil and redrawn every time the ear changes its mind. Only sure words go in pen. A pencil mistake the ear fixes vanishes, and a sticker that came off stays off.
- **Stopping for breath.** When you stop, you say the ending softly («الرَّحِيمْ»). A sound meter hears the 0.1 s of quiet after the word, and the helper accepts the soft ending. Without a stop, the ending has to be exact. While it can't tell yet, it waits a blink instead of flashing red.
- **Going back.** Repeating words since your start is fine: no red, nothing uncovered twice. Going back before your start gets a red line.
- **Same words in many places, someone talking, pressing stop.**
  - Identical ayahs: it waits until the words fit only one place.
  - Unsure noises (someone saying «نَعَمْ») are ignored.
  - Stop writes everything in pen, uncovers the page and shows your score.
- **30-second ear.** Every so often a fresh ear takes over. Every word's time is on one stopwatch started at record. Words before the new ear started are written in pen, and words both ears heard are kept once.

## Audio offsets (#19)

`CommittedState.offsets` maps a flat word index to the sample (16 kHz, counted from session start) at which the tracker first committed it: the start of the ASR word that resolved it, or the clock at a Reveal press. A skipped word shares the time of the word that exposed the skip. First stamp wins; the field is write-only for scoring.

The recording writer pads capture gaps with silence. A sample position on the capture timeline maps to file time as sample / 16 000. The ASR counts fed samples, so if capture drops samples, later ASR offsets can lead the recording by the omitted duration. The store keeps seconds (`word_results.audio_offset`, `mistakes.audio_offset`, nullable, nil without a recording). Error bound: ASR word times are decode positions quantised to a 300 ms block, so a mark can sit up to ~0.3 s from the spoken word (earlier or later), plus the AAC encoder delay (a few tens of ms). Words revealed only at `end()` have no offset. Exact per-word times are card #55.
