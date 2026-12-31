#include <R.h>
#include <Rinternals.h>
#include <string.h>

// Reject non-ASCII and classed columns before R groups strings. Equal text in
// different encodings need not have the same serialized representation.
static int text_profile(SEXP x, int require_clean) {
    SEXP first = STRING_ELT(x, 0), last = R_NilValue;
    int varying = 0;
    for (R_xlen_t i = 0; i < XLENGTH(x); ++i) {
        SEXP value = STRING_ELT(x, i);
        if (value != first) varying = 1;
        if (value == NA_STRING || value == last) continue;
        last = value;
        if (Rf_getCharCE(value) != CE_NATIVE) return -1;
        const unsigned char *p = (const unsigned char *) CHAR(value);
        if (require_clean && (*p == '_' || *p == '*' || *p == ' ')) return -1;
        int previous = 0;
        while (*p) {
            if (*p > 127) return -1;
            if (require_clean && (*p < 32 || (*p == ' ' && previous == ' '))) return -1;
            previous = *p++;
        }
        if (require_clean && (previous == '_' || previous == '*' || previous == ' ')) return -1;
    }
    return varying;
}

// -1 means use the general path. 0 and 1 distinguish constants from varying
// columns. Constants still take part in every ToxVal source hash.
SEXP column_profile(SEXP x, SEXP clean) {
    R_xlen_t n = XLENGTH(x);
    if (!n || Rf_isObject(x) || Rf_isArray(x)) return Rf_ScalarInteger(-1);
    if (TYPEOF(x) == STRSXP) return Rf_ScalarInteger(text_profile(x, Rf_asLogical(clean)));
    if (TYPEOF(x) == REALSXP) {
        const double *v = REAL(x);
        for (R_xlen_t i = 1; i < n; ++i)
            if (memcmp(v, v + i, sizeof(double)) != 0) return Rf_ScalarInteger(1);
    } else if (TYPEOF(x) == INTSXP || TYPEOF(x) == LGLSXP) {
        const int *v = TYPEOF(x) == INTSXP ? INTEGER(x) : LOGICAL(x);
        for (R_xlen_t i = 1; i < n; ++i)
            if (v[0] != v[i]) return Rf_ScalarInteger(1);
    } else {
        return Rf_ScalarInteger(-1);
    }
    return Rf_ScalarInteger(0);
}
