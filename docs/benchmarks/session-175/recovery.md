# Can a reviewer save while another run finishes?

**Yes, on the local test host with separate, disposable databases.** A Shiny
review stayed open as a headless process read the decision and added a second
one. A worker that had started before the edit could publish a complete
snapshot, but could no longer change the current run. This exercised the real
review module with a test adapter. Live projects still use the existing
workflow.

[Reproduce the experiments](../../../scripts/session-benchmark/README.md#run-individual-probes) ·
[Three contention trials](concurrency.csv) ·
[Recording and replay](../../../scripts/session-benchmark/recovery.R) ·
[Publication experiment](../../../scripts/session-benchmark/publication.R)

## Decisions and lookups

The [SQLite prototype](../../../scripts/session-benchmark/sqlite.R) kept
project settings, the revision, event history, a checkpoint revision and
the current run in one file. A second file held disposable, source-scoped
answers. Every process opened its own connections. The test used SQLite
3.54.1 on local ext4. It checked the linked library, application ID, schema
version, WAL, full synchronization, foreign keys and `quick_check` on open.
It conservatively requires 3.51.3 or later for the
[WAL reset fix](https://sqlite.org/wal.html#the_wal_reset_bug). The decision
store uses [FULL synchronization](https://sqlite.org/pragma.html#pragma_synchronous)
on every connection.

CONCERT validates the choice and captures the evidence before acquiring the
writer lock. The transaction checks **both** the revision and the run,
inserts one checksummed event with a unique request ID and moves the checkpoint
atomically. A retry must supply the exact original record and base. A stale
request needs fresh evidence. A read transaction checks for gaps, checksum
changes and checkpoint disagreement before replaying the existing JSONL format.

An early trial detected a mismatched checkpoint on replay, but the next
save could overwrite the discrepancy. Each save, retry and run registration
now checks the checkpoint against the latest revision and verifies that
event's checksum inside the write transaction. Reopening and replay check
the complete sequence and every event checksum. This keeps full scans out
of the write lock. Changes to older events during an open session may only
be detected on replay or reconnect. The three trials below used these
guards at `c1d3dc4`.

| Experiment | Observed result |
| --- | --- |
| Two writers read the same revision, with a 160 ms initial block | One commit and one stale rejection in each trial. Two overlapping sets of 200 lookups left all 399 distinct answers. |
| A reader held an old revision across 100 commits | Its view stayed stable. After release it saw the new checkpoint. The WAL reached 1,404,952 bytes. |
| One save, including its commit | The three 100-save trials had medians of 3, 5 and 3 ms. Their 95th percentiles were 7.05, 12 and 6 ms. |
| Project and cache writers deliberately kept busy | Both writes failed visibly in each trial. No extra event or cached miss appeared. Project timeout took 391–395 ms, median 392 ms. |
| Kill a worker after staging a save, then kill another just after commit | The first save rolled back. The second survived. Resubmitting the same request returned revision 102 with exactly 102 events. |
| Impose a database page limit, truncate a copy or change valid JSON in an event | A full database kept the prior checkpoint, a truncated file failed open checks, and replay rejected the altered event. An online backup restored identical history and passed the integrity check. |
| Corrupt a cache block or lock its writer | The timing harness stopped. In a separate opt-in failure test the adapter warned once, bypassed the damaged store and made the lookup again. Neither failure counted as a negative answer. |

Three 50 ms acquisition waits proved too short when a writer held the lock
for 141 ms. Three of five cold races exhausted the waits. Preparing the digest
outside the transaction and allowing three 125 ms waits solved the tested
case. Only `BEGIN IMMEDIATE` acquisition is retried. After uncertain commit
status, reconnect and inspect the request ID before resubmitting. Keep readers
short to give the WAL a chance to checkpoint.

An unplanned host interruption also stopped a synthetic Shiny export. On
private copies from the stopped process, the 4,096-byte main cache file alone
failed validation. Including its 655,112-byte WAL recovered 2,950 answers from
two sources. All matched the repeated run, including their typed values.
Integrity and foreign key checks passed. The interrupted export did not count
as a timing result. Use a [SQLite online backup](https://sqlite.org/backup.html)
for a live database. Never copy a live main file on its own or discard an
unexamined journal.

One additional failure was destructive on a **disposable copy**. Creating
a new database at an apparently unused path discarded the orphaned WAL
from that interruption. The prototype now reserves the name during
initialization and refuses a main file, WAL, shared-memory file or rollback
journal already at the target. Repeating the experiment left the WAL
byte-identical and created no main file. If a creator dies, keep its
reservation and [matching journals](https://sqlite.org/howtocorrupt.html)
for investigation. Use a different directory for fresh work.

A repeat of the backup experiment could replace its previous backup
before failing on another existing output. The recovery drill now reserves
a new directory before it starts. It closes the verified backup and checks
for a leftover WAL before copying bytes to simulate damage. Retrying after
another decision left the first backup's hash and history unchanged.

Use one direct name for the writable file. In a separate trial, creating a
database through a dangling symbolic link created the link target. Opening
two hard links to a closed database also succeeded. [SQLite describes the
risk of multiple names](https://www.sqlite.org/howtocorrupt.html) for a
writer trying to find its journal after a crash. The prototype now rejects
linked database and journal paths before connecting. Tests cover all three
journal types and both names of a hard-linked database. Keep the directory
private and do not rename files or create links while a connection is open.

## Run publication and rollback

The [standalone writer](../../../inst/scripts/curation_snapshots.R) builds
under a private sibling directory, checkpoints, closes, seals and verifies
the database, then creates a hard link without replacing an existing path.
A retry verifies the complete receipt and content. A different run, stale
journal, duplicate source key or ambiguous pending-row mapping fails closed.
Only the disposable experiment adds registration in SQLite.

The writer rechecks for a journal immediately before linking. In a test,
a journal appeared during the private build. The target stayed empty and
the journal stayed intact. A separate test replaced the source after
the run lock was checked. The snapshot plan kept the original verified
input checksum and a subsequent retry rejected the changed file.

* One worker died immediately before linking B. Another died just after
  linking it. Readers saw either no file or a complete database.
  Retrying registration twice advanced to B once. A reader of A kept working.
* D finished ahead of C. C could not replace D. While E waited, a reviewer
  saved an explicit registered-mixture choice through the Shiny module.
  E could no longer replace D either. An unfinished run and an exported run
  with incomplete review also needed reconciliation. Of seven jobs, three
  advanced the pointer and four required reconciliation.
* After lookup eviction, a fresh R process replayed the Shiny choice and
  made a second decision. The open session observed revision 2 through
  `reactivePoll`. Another process reopened the history. Accepted identities
  and the saved evidence still matched. The test advanced Shiny's clock
  explicitly. Production notification latency remains unmeasured.

For a future pilot, preserve the original JSONL and list inputs, decisions,
evidence, reference versions and checksummed checkpoints. Import to a fresh
file and compare a full replay before switching writers. To roll back, pause
writers, back up the database, export through the last confirmed revision to
**new** JSONL, verify replay against the checkpoint, then resume the legacy
workflow. Keep both histories for reconciliation if checks disagree. No
project conversion, live catalog or automatic deletion ran in this spike.

## Deployment boundary

| Environment | Evidence and decision |
| --- | --- |
| Local Linux, single host | Tested independent R processes, lock contention, private scratch and cleanup, page limits, worker termination, backup and restoration. Require hard links, local locks and space for concurrent readers, temporary exports and journals. |
| Posit Connect | Unverified. Check [process placement](https://docs.posit.co/connect/admin/process-management/index.html) and [persistent paths](https://docs.posit.co/connect/user/structuring-content/) on the actual deployment. Test redeploy, concurrent processes, capacity limits and cleanup before enabling writes. |
| shinyapps.io | Unverified. Its [local files are ephemeral](https://docs.posit.co/shinyapps.io/guide/storage/). Do not rely on them for durable decisions or sharing across instances. |

[SQLite WAL requires a single host](https://sqlite.org/wal.html).
Exclude network shares and multi-host writers. Follow
[DuckDB's process model](https://duckdb.org/docs/1.5/connect/concurrency)
by allowing multiple readers only after the writer closes. Give each reader
private local scratch. Monitor actual free disk and process memory as well as
[engine settings](https://duckdb.org/docs/1.5/configuration/overview).
Process kills and a database page limit do not simulate power loss, storage
hardware faults or hosted filesystem quotas. Checksums detect accidental
changes. Keep trusted receipts and archive digests separately.
