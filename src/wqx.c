#include <R.h>
#include <Rinternals.h>
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>
#include <string.h>

typedef unsigned char Byte;
typedef struct {
    Byte counts[128];
    int len;
    Byte text[255];
} Name;

static void index_name(Name *key, SEXP s) {
    key->len = LENGTH(s);
    if (s == NA_STRING || key->len < 1 || key->len > 255)
        Rf_error("Expected a WQX name of 1 to 255 bytes");
    memcpy(key->text, CHAR(s), key->len);
    memset(key->counts, 0, sizeof key->counts);
    for (int i = 0; i < key->len; ++i) {
        if (key->text[i] >= 128) Rf_error("Expected an ASCII WQX name");
        key->counts[key->text[i]]++;
    }
}

// For each character, pair positions from left to right within the Jaro
// window. Swapping the two strings gives the same pairs: either their first
// positions can pair, or the earlier one is out of range for all later ones.
static double distance(const Name *q, const Name *d, const Byte *first, const Byte *next) {
    Byte cursor[128], used[256] = {0}, matched[256];
    memcpy(cursor, first, sizeof cursor);
    int width = (q->len > d->len ? q->len : d->len) / 2 - 1;
    if (width < 0) width = 0;
    int n = 0;
    for (int i = 0; i < d->len; ++i) {
        Byte ch = d->text[i];
        int j = cursor[ch];
        while (j < i - width) j = next[j];
        if (j != 255 && j <= i + width) {
            matched[n++] = ch;
            used[j] = 1;
            j = next[j];
        }
        cursor[ch] = j;
    }
    if (!n) return 1.0;
    int k = 0, different = 0;
    for (int j = 0; j < q->len; ++j) {
        if (used[j]) different += (q->text[j] != matched[k++]);
    }
    return 1.0 - (n / (double)q->len + n / (double)d->len + 1.0 - different * 0.5 / n) / 3.0;
}

// Only shortlist candidates. R computes the final distances with stringdist,
// including every potential tie in dictionary order. Allow extra rounding
// slack beyond the 1e-12 tolerance used to classify ties.
static int shortlist(const Name *q, const Name *dict, int n, int *indices) {
    Byte first[128], next[256];
    memset(first, 255, sizeof first); // 255 is outside the valid positions 0..254.
    for (int j = q->len - 1; j >= 0; --j) {
        next[j] = first[q->text[j]];
        first[q->text[j]] = j;
    }

    int count = 0;
    double best = 1.0;
    for (int j = 0; j < n; ++j) {
        const Name *d = dict + j;
        // At most m characters can match, even with an unlimited window.
        int m = 0;
        for (int k = 0; k < 128; ++k)
            m += q->counts[k] < d->counts[k] ? q->counts[k] : d->counts[k];
        if ((2.0 - m * (1.0 / q->len + 1.0 / d->len)) / 3.0 > best + 2e-12) continue;
        double score = distance(q, d, first, next);
        if (score < best - 2e-12) count = 0;
        if (score <= best + 2e-12) indices[count++] = j + 1;
        if (score < best) best = score;
    }
    return count;
}

static SEXP wqx_candidates(SEXP queries, SEXP dictionary, SEXP workers) {
    if (TYPEOF(queries) != STRSXP || TYPEOF(dictionary) != STRSXP || XLENGTH(queries) > 128)
        Rf_error("Expected a block of up to 128 names and a character dictionary");
    int rows = Rf_length(queries), n = Rf_length(dictionary);
    Name *dict = (Name *) R_alloc(n, sizeof(Name));
    Name *keys = (Name *) R_alloc(rows, sizeof(Name));
    int *indices = (int *) R_alloc((size_t) n * rows, sizeof(int));
    int sizes[128];
    for (int i = 0; i < n; ++i) index_name(dict + i, STRING_ELT(dictionary, i));
    for (int i = 0; i < rows; ++i) index_name(keys + i, STRING_ELT(queries, i));
    R_CheckUserInterrupt();
    // Worker threads use only preallocated C memory, never the R API.
#ifdef _OPENMP
    int threads = Rf_asInteger(workers);
    if (threads < 1) threads = 1;
    if (threads > 4) threads = 4;
#pragma omp parallel for num_threads(threads) schedule(dynamic)
#else
    (void) workers;
#endif
    for (int i = 0; i < rows; ++i)
        sizes[i] = shortlist(keys + i, dict, n, indices + (size_t) i * n);

    SEXP out = PROTECT(Rf_allocVector(VECSXP, rows));
    for (int i = 0; i < rows; ++i) {
        SEXP hits = PROTECT(Rf_allocVector(INTSXP, sizes[i]));
        memcpy(INTEGER(hits), indices + (size_t) i * n, sizes[i] * sizeof(int));
        SET_VECTOR_ELT(out, i, hits);
        UNPROTECT(1);
    }
    UNPROTECT(1);
    return out;
}

SEXP column_profile(SEXP x, SEXP clean);

static const R_CallMethodDef methods[] = {
    {"column_profile", (DL_FUNC) &column_profile, 2},
    {"wqx_candidates", (DL_FUNC) &wqx_candidates, 3},
    {NULL, NULL, 0}
};

void attribute_visible R_init_concert(DllInfo *dll) {
    R_registerRoutines(dll, NULL, methods, NULL, NULL);
    R_useDynamicSymbols(dll, FALSE);
    R_forceSymbols(dll, TRUE);
}
