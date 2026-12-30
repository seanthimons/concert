# Each use is an independent element-wise conversion. Never share results
# across runs, across encodings or between values with different attributes.
repeated_text <- function(x) {
  if (length(x) < 1000L || !is.character(x) || !is.null(attributes(x)) || .Call(C_column_profile, x, FALSE) < 0L) {
    return(NULL)
  }
  values <- unique(x)
  if (length(values) * 2 >= length(x)) {
    return(NULL)
  }
  list(values = values, index = match(x, values))
}

# Calling the same conversion on the distinct input takes its ordinary path.
map_repeated_text <- function(x, convert) {
  keys <- repeated_text(x)
  if (is.null(keys)) {
    return(NULL)
  }
  result <- convert(keys$values)
  if (is.data.frame(result)) result[keys$index, , drop = FALSE] else result[keys$index]
}
