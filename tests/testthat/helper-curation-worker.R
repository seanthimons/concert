# These observer tests install process-local chemistry doubles. Keep the
# serialization boundary. Exercise actual child processes in test_curation_worker.R.
local_inline_curation <- function(env = parent.frame()) {
  testthat::local_mocked_bindings(
    launch_curation_worker = function(job, directory) {
      saveRDS(job, file.path(directory, "request.rds"), compress = FALSE)
      result <- concert:::curation_worker_entry(directory)
      list(is_alive = function() FALSE, get_result = function() result)
    },
    .package = "concert",
    .env = env
  )
}
