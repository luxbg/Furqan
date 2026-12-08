# Furqan logo guide

**Idea:** voice ring. Bars fill clockwise as you recite: white/ink = recited, grey = still to come, red = mistake. Centre is an ayah-end rosette with an amber dot (the app's current-word highlight).

## Colours (taken from the app)
| Role | HEX | Source in app |
|---|---|---|
| Charcoal (bg / ink) | #242322 | `ContentView.pageBackground` |
| White (recited, on dark) | #FFFFFF | page text |
| Warm grey (pending) | #C7C2B8 | `SVGPageView` placeholder segments (35% on dark = #5D5B56) |
| Mistake red | #D9453B | `SVGPageView` error segment |
| Amber (centre dot) | #FFC94A | `SVGPageView` word highlight |

## Files
- `furqan-symbol.svg` light-background master (24 bars, 48 px+). `furqan-symbol-small.svg` 12-bar cut for <48 px.
- `*-on-dark.svg` same for dark backgrounds (primary, matches the app).
- `furqan-lockup-horizontal / -bilingual / -stacked` (+ `-on-dark`), `furqan-wordmark*`, `furqan-wordmark-arabic*`: outlined text, no fonts needed.
- `*-black / -white / -mono-242322` one-colour (grey, red, amber lost).
- `furqan-app-icon*`, `furqan-icon-square/maskable`, `furqan-favicon`, `favicon.*`, `icon-*.png`, `apple-touch-icon.png`, `maskable-512.png` icon set.

## Rules
- Clear space: one rosette diameter all round.
- Min size: master 48 px, small cut 16 px.
- Don't recolour bars, rotate, add effects, or change bar count outside the two cuts.
- Red = wrong, only. Amber = centre dot only.

## Open items
- Latin wordmark: Inter SemiBold (OFL, licence in `../fonts-licenses/`). Arabic فُرۡقَان (damma, sukun, fatha): KFGQPC HAFS Uthmanic Script (UthmanicHafs_V22), outlined, emboldened with a 3.2/100 round stroke (font has one weight). Its EULA is proprietary, not OFL: confirm with KFGQPC that logo/trademark use is allowed before launch, or swap to Amiri Quran (OFL). Native-reader check on the Arabic still advised.
- Rosette is original geometry inspired by the mushaf marker, not traced.
- Trademark search not done.
- Web manifest/head snippet not regenerated; say if wanted.
