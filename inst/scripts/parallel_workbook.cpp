// Optional local writer for large, unstyled tables. R and writexl supply
// the structure and cell spellings. Only the main thread accesses R or ZIP.
// [[Rcpp::plugins(cpp17)]]
// [[Rcpp::plugins(openmp)]]
#include <Rcpp.h>
#include <charconv>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <exception>
#include <minizip/zip.h>
#include <stdexcept>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>
#include <zlib.h>

namespace workbook {
using std::string;
using std::vector;
using Numbers = std::unordered_map<double, string>;
// A layout or value that needs writexl is recoverable. I/O, allocation
// and compression failures must go back to the caller.
struct Unsupported {};
struct Part {
  string bytes;
  std::exception_ptr error;
  unsigned long crc = 0;
  size_t size = 0;
};
struct Column {
  string prefix;
  int type;
  vector<const char *> text;
  const int *whole = nullptr;
  const double *real = nullptr;
};
void ensure(bool ok, const char *what) {
  if (!ok)
    throw std::runtime_error(what);
}
string col(int x) {
  string s;
  do {
    s.insert(0, 1, char('A' + x % 26));
    x = x / 26 - 1;
  } while (x >= 0);
  return s;
}
vector<Column> prepare(SEXP df, int n) {
  vector<Column> columns;
  for (int j = 0; j < Rf_length(df); ++j) {
    SEXP v = VECTOR_ELT(df, j);
    ensure(!Rf_isObject(v) && Rf_length(v) == n && !Rf_isMatrix(v), "Unsupported column");
    Column c;
    c.type = TYPEOF(v);
    c.prefix = "<c r=\"" + col(j);
    if (c.type == STRSXP) {
      // Materialize any deferred strings before taking pointers. Argument
      // sheets keeps their backing vectors reachable throughout the call.
      const SEXP *strings = STRING_PTR_RO(v);
      c.text.resize(n);
      bool any = false;
      for (int i = 0; i < n; ++i) {
        SEXP s = strings[i];
        // Match writexl's encoding before the workers start. Translations
        // allocated by R remain live for the duration of this call.
        if (s != NA_STRING && Rf_getCharCE(s) == CE_BYTES)
          throw Unsupported{};
        const char *p = (s == NA_STRING ? nullptr : Rf_translateCharUTF8(s));
        c.text[i] = p && p[0] ? p : nullptr;
        any |= (c.text[i] != nullptr);
      }
      if (!any)
        continue;
    } else if (c.type == INTSXP)
      c.whole = INTEGER(v);
    else if (c.type == LGLSXP)
      c.whole = LOGICAL(v);
    else if (c.type == REALSXP)
      c.real = REAL(v);
    else
      throw std::runtime_error("Nonprimitive column");
    columns.push_back(std::move(c));
  }
  return columns;
}
// Only the three XML text delimiters need escaping for these cells.
// Delegate whitespace preservation, control escapes and long text to writexl.
void append_text(string &out, const char *s) {
  if (*s == ' ')
    throw Unsupported{};
  const char *start = s;
  const char *p = s;
  for (; *p; ++p) {
    const auto b = static_cast<unsigned char>(*p);
    if (b < 32 || b == 127 || (b == '_' && p[1] == 'x') || p - s >= 32767)
      throw Unsupported{};
    if (b == '<' || b == '>' || b == '&') {
      out.append(start, p - start);
      out += b == '<' ? "&lt;" : b == '>' ? "&gt;" : "&amp;";
      start = p + 1;
    }
  }
  if (p != s && p[-1] == ' ')
    throw Unsupported{};
  out.append(start, p - start);
}
void write_rows(string &out, const vector<Column> &columns, const Numbers &numbers, int lo, int hi) {
  // No R or Rcpp calls in this section. Columns remain protected by the caller.
  for (int i = lo; i < hi; i++) {

    char digits[24];
    auto p = std::to_chars(digits, digits + 24, i + 2);
    const std::string_view row(digits, p.ptr - digits);
    out += "<row r=\"";
    out += row;
    out += "\">";
    const size_t start = out.size();
    for (const auto &c : columns) {
      if (c.type == STRSXP) {
        auto s = c.text[i];
        if (!s)
          continue;
        out += c.prefix;
        out += row;
        out += "\" t=\"inlineStr\"><is><t>";
        append_text(out, s);
        out += "</t></is></c>";
      } else if (c.type == REALSXP) {
        auto val = c.real[i];
        if (std::isnan(val))
          continue;
        if (val == 0. && std::signbit(val))
          throw Unsupported{};
        auto token = numbers.find(val);
        ensure(token != numbers.end(), "Unknown numeric XML value");
        out += c.prefix;
        out += row;
        out += "\"><v>";
        out += token->second;
        out += "</v></c>";
      } else {
        int val = c.whole[i];
        if (val == INT_MIN)
          continue;
        out += c.prefix;
        out += row;
        if (c.type == LGLSXP)
          out += val ? "\" t=\"b\"><v>1</v></c>" : "\" t=\"b\"><v>0</v></c>";
        else {
          char z[22];
          auto e = std::to_chars(z, z + 22, val);
          out += "\"><v>";
          out.append(z, e.ptr - z);
          out += "</v></c>";
        }
      }
      if (out.size() > 32u * 1024u * 1024u)
        throw Unsupported{};
    }
    if (out.size() == start)
      throw Unsupported{};
    out += "</row>";
  }
}
void pack(const string &xml, Part &block, int level, bool last) {
  ensure(xml.size() < UINT_MAX / 2, "Oversize XML slice");
  block.size = xml.size();
  block.crc = crc32(0L, (const Bytef *)xml.data(), (uInt)xml.size());
  block.bytes.resize(compressBound(xml.size()) + 2048);
  z_stream stream{};
  ensure(deflateInit2(&stream, level, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY) == Z_OK, "deflate init");
  stream.next_in = (Bytef *)xml.data();
  stream.avail_in = xml.size();
  stream.next_out = (Bytef *)block.bytes.data();
  stream.avail_out = block.bytes.size();
  // Non-final blocks flush to a byte boundary. In order they form one raw
  // Deflate stream. The caller combines CRCs over uncompressed XML bytes.
  const int rc = deflate(&stream, last ? Z_FINISH : Z_SYNC_FLUSH);
  bool ok = rc == (last ? Z_STREAM_END : Z_OK) && stream.avail_in == 0 && stream.avail_out != 0;
  block.bytes.resize(stream.total_out);
  deflateEnd(&stream);
  ensure(ok, "deflate failed");
}
void body(zipFile file, SEXP df, int n, const string &templ, const Numbers &nums, int nthr, int level,
          int nblock) {
  auto columns = prepare(df, n);
  size_t a = templ.find("</row>"), b = templ.find("</sheetData>");
  if (a == string::npos || b == string::npos || a >= b)
    throw Unsupported{};
  string prefix = templ.substr(0, a + 6), suffix = templ.substr(b);
  size_t dim = prefix.find("<dimension ref=\"A1:"), end = prefix.find("\"/>", dim);
  if (dim == string::npos || end == string::npos)
    throw Unsupported{};
  size_t first = prefix.find_first_of("0123456789", dim + std::strlen("<dimension ref=\"A1:"));
  ensure(first != string::npos && first < end, "Cannot replace dimension");
  prefix.replace(first, end - first, std::to_string(n + 1));
  unsigned long crc = 0;
  uint64_t size = 0;
  for (int k = 0; k < n; k += nthr * nblock) {
    auto count = std::min(nthr, (n - k + nblock - 1) / nblock);
    vector<Part> blocks(count);
#pragma omp parallel for schedule(static) num_threads(nthr)
    for (int slot = 0; slot < count; slot++) {
      try {
        int lo = k + slot * nblock, hi = std::min(n, lo + nblock);
        string out;
        out.reserve((hi - lo) * std::min<size_t>(2600, columns.size() * 35));
        if (lo == 0)
          out += prefix;
        write_rows(out, columns, nums, lo, hi);
        if (hi == n)
          out += suffix;
        pack(out, blocks[slot], level, hi == n);
      } catch (...) {
        blocks[slot].error = std::current_exception();
      }
    }
    for (auto &piece : blocks) {
      if (piece.error)
        std::rethrow_exception(piece.error);
      ensure(zipWriteInFileInZip(file, piece.bytes.data(), (unsigned)piece.bytes.size()) == ZIP_OK,
             "Block write");
      crc = crc32_combine(crc, piece.crc, piece.size);
      size += piece.size;
    }
    Rcpp::checkUserInterrupt();
  }
  ensure(size < 0xffffffffULL, "Sheet needs Zip64");
  ensure(zipCloseFileInZipRaw64(file, size, crc) == ZIP_OK, "Raw close");
}
} // namespace workbook

// [[Rcpp::export]]
bool emit_xlsx(Rcpp::List sheets, Rcpp::List parts, Rcpp::IntegerVector indexes, Rcpp::IntegerVector lengths,
               Rcpp::NumericVector values, Rcpp::CharacterVector texts, std::string target, int threads) {
  const int level = 6;
  const int chunksize = 2048;
  using namespace workbook;
  ensure(threads > 0 && threads <= 4, "Check export parameters");
  ensure(parts.size() == indexes.size() && texts.size() == values.size(), "Mismatched metadata");
  Numbers numbers;
  for (int i = 0; i < values.size(); ++i)
    numbers[values[i]] = Rcpp::as<string>(texts[i]);
  Rcpp::CharacterVector names = parts.names();
  zipFile file = zipOpen64(target.c_str(), APPEND_STATUS_CREATE);
  ensure(file != nullptr, "Zip target");
  try {
    for (int i = 0; i < parts.size(); ++i) {
      string name = Rcpp::as<string>(names[i]);
      Rcpp::RawVector contents = parts[i];
      int j = indexes[i] - 1;
      bool big = j >= 0;
      zip_fileinfo info{};
      info.tmz_date.tm_year = 1980;
      info.tmz_date.tm_mday = 1;
      ensure(zipOpenNewFileInZip2_64(file, name.c_str(), &info, nullptr, 0, nullptr, 0, nullptr, Z_DEFLATED,
                                     level, big ? 1 : 0, 0) == ZIP_OK,
             "Opening entry");
      if (big) {
        ensure(j < sheets.size() && j < lengths.size(), "Invalid sheet number");
        body(file, sheets[j], lengths[j], string((const char *)contents.begin(), contents.size()), numbers,
             threads, level, chunksize);
      } else {
        ensure(zipWriteInFileInZip(file, contents.begin(), contents.size()) == ZIP_OK, "Metadata write");
        ensure(zipCloseFileInZip(file) == ZIP_OK, "Metadata close");
      }
    }
  } catch (const Unsupported &) {
    zipClose(file, nullptr);
    return false;
  } catch (...) {
    zipClose(file, nullptr);
    throw;
  }
  ensure(zipClose(file, nullptr) == ZIP_OK, "Zip close");
  return true;
}
