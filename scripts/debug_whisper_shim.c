// Thin C wrapper over whisper.cpp so debug_transcribe.py can call the same
// decode as QuranTranscriber.transcribeDetailed without mirroring
// whisper_full_params in ctypes.
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include "whisper.h"

typedef struct {
    struct whisper_context *ctx;
    struct whisper_state *state;
    int ts_mode;   // 0 none, 1 DTW, 2 heuristic token timestamps (QT_TS=dtw|heur); token records then carry t0/t1/t_dtw
} qt_handle;

qt_handle *qt_init(const char *model_path) {
    struct whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = true;
    cparams.flash_attn = !(getenv("QT_NO_FLASH") && getenv("QT_NO_FLASH")[0] == '1');
    int ts_mode = 0;
    const char *tsenv = getenv("QT_TS");
    if (tsenv && !strcmp(tsenv, "dtw")) {
        ts_mode = 1;
        cparams.flash_attn = false;   // DTW needs the cross-attention weights
        cparams.dtw_token_timestamps = true;
        cparams.dtw_aheads_preset = WHISPER_AHEADS_LARGE_V3_TURBO;
    } else if (tsenv && !strcmp(tsenv, "heur")) {
        ts_mode = 2;
    }
    struct whisper_context *ctx = whisper_init_from_file_with_params_no_state(model_path, cparams);
    if (!ctx) return NULL;
    struct whisper_state *state = whisper_init_state(ctx);
    if (!state) return NULL;
    qt_handle *h = malloc(sizeof(qt_handle));
    h->ctx = ctx;
    h->state = state;
    h->ts_mode = ts_mode;
    return h;
}

// Returns 0 on success; text is written NUL-terminated into out. All
// tunables are per-call so the debug UI can change them live.
int qt_transcribe(qt_handle *h, const float *samples, int n, char *out, int out_len,
                  int ctx_margin, int ctx_rounding, int n_threads, float no_speech_thold,
                  float temperature, int suppress_blank, int no_context, int single_segment,
                  int max_tokens, const char *prompt, float *min_p,
                  char *toks, int toks_len) {
    struct whisper_full_params p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    p.print_progress = false;
    p.print_realtime = false;
    p.print_special = false;
    p.print_timestamps = false;
    p.no_timestamps = h->ts_mode == 2 ? false : true;
    p.token_timestamps = h->ts_mode != 0;
    p.single_segment = single_segment;
    p.no_context = no_context;
    p.n_threads = n_threads;
    p.suppress_blank = suppress_blank;
    p.no_speech_thold = no_speech_thold;
    // Shrink the encoder window to the audio (50 frames/s + margin,
    // rounded up), same as the app. ctx_margin < 0 = full 30s (1500).
    int ctx = 1500;
    if (ctx_margin >= 0) {
        int frames = (int)((double)n / 16000.0 * 50.0 + 0.999999) + ctx_margin;
        int r = ctx_rounding < 1 ? 1 : ctx_rounding;
        ctx = (frames + r - 1) / r * r;
        if (ctx < 256) ctx = 256;
        if (ctx > 1500) ctx = 1500;
    }
    p.audio_ctx = ctx;
    p.temperature = temperature;
    p.temperature_inc = 0;
    p.translate = false;
    p.language = "ar";
    p.greedy.best_of = 1;
    p.max_tokens = max_tokens;
    if (prompt && prompt[0]) p.initial_prompt = prompt;

    out[0] = 0;
    toks[0] = 0;
    int tlen = 0;
    *min_p = 1.0f;
    if (whisper_full_with_state(h->ctx, h->state, p, samples, n) != 0) return 1;
    int len = 0;
    whisper_token eot = whisper_token_eot(h->ctx);
    int segs = whisper_full_n_segments_from_state(h->state);
    for (int i = 0; i < segs; i++) {
        const char *t = whisper_full_get_segment_text_from_state(h->state, i);
        if (t) {
            int l = (int)strlen(t);
            if (len + l >= out_len) l = out_len - len - 1;
            memcpy(out + len, t, l);
            len += l;
        }
        int nt = whisper_full_n_tokens_from_state(h->state, i);
        for (int k = 0; k < nt; k++) {
            if (whisper_full_get_token_id_from_state(h->state, i, k) >= eot) continue;
            float tp = whisper_full_get_token_p_from_state(h->state, i, k);
            if (tp < *min_p) *min_p = tp;
            whisper_token tid = whisper_full_get_token_id_from_state(h->state, i, k);
            const char *ts = whisper_token_to_str(h->ctx, tid);
            if (h->ts_mode) {
                whisper_token_data td = whisper_full_get_token_data_from_state(h->state, i, k);
                if (ts && tlen + (int)strlen(ts) + 64 < toks_len)
                    tlen += snprintf(toks + tlen, toks_len - tlen, "%.4f\t%lld\t%lld\t%lld\t%s\x1e", tp,
                                     (long long)td.t0, (long long)td.t1, (long long)td.t_dtw, ts);
            } else if (ts && tlen + (int)strlen(ts) + 16 < toks_len)
                tlen += snprintf(toks + tlen, toks_len - tlen, "%.4f\t%s\x1e", tp, ts);
        }
    }
    out[len] = 0;
    return 0;
}

void qt_free(qt_handle *h) {
    if (!h) return;
    whisper_free_state(h->state);
    whisper_free(h->ctx);
    free(h);
}
