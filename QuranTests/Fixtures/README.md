# Fixtures

- `audio/<name>.{wav,m4a,mp3}` - user recordings (git-lfs): recitations, some with deliberate mistakes.
- `audio/<name>.expected.json` - what was recited: start surah/ayah and the deliberate mistakes
  (`{"surah","ayah","word" (1-based in the ayah),"kind":"wrong|skip|tashkeel|backtrack"}`).
- `audio/mistakes/` - short clips, one mistake each; `mistakes.json` has the spoken vs Quran words.
