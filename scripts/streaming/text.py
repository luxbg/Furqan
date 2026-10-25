"""Arabic text helpers - Python ports of Quran/Data/ArabicNormalization.swift."""
import re
import unicodedata

_MARKS = set(range(0x0610, 0x061B)) | set(range(0x064B, 0x0660)) | {0x0670} | set(range(0x06D6, 0x06EE)) | {0x0640}
_HAMZA = {0x0621, 0x0622, 0x0623, 0x0624, 0x0625, 0x0626, 0x0671}


def skeleton(s: str) -> str:
    out = []
    for ch in s:
        c = ord(ch)
        if c in _MARKS:
            continue
        if c in _HAMZA:
            out.append("ا")
        elif c == 0x0629:
            out.append("ت")
        else:
            out.append(ch)
    return re.sub(" +", " ", "".join(out)).strip()


def tashkeel(s: str) -> str:
    """Tashkeel-aware normal form (keeps the 8 standard diacritics)."""
    out = []
    for ch in s:
        c = ord(ch)
        if c in (0x0640, 0x0670):
            continue
        if c in _HAMZA:
            out.append("ا")
        elif c == 0x06E1:
            out.append("ْ")
        elif 0x0610 <= c <= 0x061A or 0x0653 <= c <= 0x065F or 0x06D6 <= c <= 0x06ED:
            continue
        else:
            out.append(ch)
    return unicodedata.normalize("NFC", re.sub(" +", " ", "".join(out)).strip())


def is_word(token: str) -> bool:
    return bool(skeleton(token))


def split_words(text: str) -> list[str]:
    return [w for w in text.split() if is_word(w)]


def has_loop(words: list[str], max_n: int = 3, reps: int = 3) -> bool:
    """Any n-gram (n <= max_n) repeated `reps`+ times consecutively."""
    for n in range(1, max_n + 1):
        for i in range(len(words) - n * reps + 1):
            g = words[i:i + n]
            if all(words[i + r * n:i + (r + 1) * n] == g for r in range(1, reps)):
                return True
    return False


def collapse_loops(words: list[str]) -> list[str]:
    """Collapses any n-gram (n <= 3) repeated 3+ times to one copy."""
    keep = list(range(len(words)))
    changed = True
    while changed:
        changed = False
        w = [words[k] for k in keep]
        for n in (1, 2, 3):
            if len(w) < n * 3:
                continue
            i = 0
            while i + n * 3 <= len(w):
                g = w[i:i + n]
                reps = 1
                while i + (reps + 1) * n <= len(w) and w[i + reps * n:i + (reps + 1) * n] == g:
                    reps += 1
                if reps >= 3:
                    del keep[i + n:i + reps * n]
                    changed = True
                    break
                i += 1
            if changed:
                break
    return [words[k] for k in keep]


_ARABIC_PUNCT = set(".,:;!?\u060c\u061b\u061f\"'()[]-")


def is_arabic_only(word: str) -> bool:
    """True when every character is Arabic script (plus common punctuation).
    The model is fine-tuned Arabic-only; Latin/other script means a degenerate decode."""
    for ch in word:
        c = ord(ch)
        if 0x0600 <= c <= 0x06FF or ch in _ARABIC_PUNCT or c in (0x200C, 0x200D, 0x200F):
            continue
        return False
    return True


_REPEAT = re.compile(r"(.+?)\1{4,}")


def is_degenerate_word(word: str) -> bool:
    """Absurdly long or internally repeating word ("زدنننننن...")."""
    sk = skeleton(word)
    return len(sk) > 16 or bool(_REPEAT.search(sk))


def tokens_to_words(tokens) -> list[tuple[str, float]]:
    """[(token text, p)] -> [(word, min token prob)]; a token with a leading
    space starts a new word. Tokens that form no Arabic letter are dropped."""
    words: list[list] = []
    for text, p in tokens:
        if text.startswith(" ") or not words:
            words.append([text.lstrip(" "), p])
        else:
            words[-1][0] += text
            words[-1][1] = min(words[-1][1], p)
    # a letter split over two byte-level tokens only becomes valid UTF-8 once re-joined
    fixed = [(w.encode("utf-8", "surrogateescape").decode("utf-8", "replace").strip(), pp) for w, pp in words]
    return [(w, pp) for w, pp in fixed if is_word(w)]


def tokens_to_words_t(tokens) -> list[tuple[str, float, int | None]]:
    """Like tokens_to_words, plus the start (10 ms units, window-relative) of each word: the DTW time of its first
    token (None when the tokens carry no times, i.e. the shim ran without QT_TS)."""
    words: list[list] = []
    for tok in tokens:
        text, p = tok[0], tok[1]
        t = tok[4] if len(tok) >= 5 else None
        if text.startswith(" ") or not words:
            words.append([text.lstrip(" "), p, t])
        else:
            words[-1][0] += text
            words[-1][1] = min(words[-1][1], p)
    fixed = [(w.encode("utf-8", "surrogateescape").decode("utf-8", "replace").strip(), pp, t) for w, pp, t in words]
    return [(w, pp, t) for w, pp, t in fixed if is_word(w)]
