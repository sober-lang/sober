# Environment variables

English | [日本語](env.ja.md)

Environment variables come in three layers. This page lists the second and the third: the variables a Sober program reads at run time.

1. Read by the compiler (`sober`) — such as `SOBER_BUILD_CACHE`. They are in `sober --help` (the development ones in `sober --help=dev`) and in [the CLI document](../cli/sober.md)
2. Read by the runtime of a generated executable — every program written in Sober reads them (the compiler too, being a Sober program). The table below
3. Read by the standard library — the table below

Declare the variables your own program reads in a [std/env](../std/env.ja.md) table: the checks on reading (required, ranges, bool spellings) and the listing (`env.Spec`) come from that table. See [examples/env_table.sober](../../examples/env_table.sober).

## Read by the runtime

| Variable | Meaning |
| --- | --- |
| `SOBER_WORKERS` | the maximum number of workers (default the number of cores). Workers are started when they are needed. Standard output stays byte-for-byte the same when it changes |
| `SOBER_PIN` | pin the workers (2 forces one CPU per worker, 1 forces each worker onto the CPUs that share its L3 cache, 0 turns pinning off; by default only Serve-shaped programs with enough allowed CPUs are pinned, one CPU per worker) |
| `SOBER_SLICE_NS` | the scheduler slice that workers pinned to a CPU ask for (nanoseconds, default 100000 = 100 µs, 0 = do not ask; takes effect on Linux 6.12 and later; workers that are not pinned do not ask) |
| `SOBER_REGION_MB` | the size limit of the main region (MiB, default 4096; rounded up to a power of two) |
| `SOBER_TASK_REGION_MB` | the size limit of a task's region (MiB, rounded up to a power of two; never above main's) |
| `SOBER_MADV_MB` | when returning the pages of a dropped region to the OS, the amount kept touched from the start (MiB, 0 = return all) |
| `SOBER_COVER` | the file a coverage-instrumented executable (`sober build --cover`) writes its marks to when it ends (nothing is written without it) |
| `SOBER_BUDGET_MB` | fix the memory ceiling (for tests — by default from the cgroup's memory.max and the installed memory) |
| `SOBER_SMALL_LOCAL` | the maximum number of returned small regions (of connection tasks) each worker keeps for itself (1 to 256, for tests — by default decided from the number of workers; the excess moves to a list shared between workers) |
| `SOBER_HASH_SEED` | the hash seed of maps (decimal — for reproduction) |
| `SOBER_IO` | choose the io path (1 / 2 read synchronously without io_uring — for comparison) |
| `SOBER_NET` | 1 fixes the network to the epoll path (for comparison) |
| `SOBER_NET_FUSE` | 0 turns off sending a keep-alive HTTP (plaintext) response without waiting for its completion before moving on to receive the next request (for isolating problems; on by default) |
| `SOBER_NET_FIXED` | 0 turns off registering a fixed file table with io_uring, so connections use plain fds (for isolating problems; on by default) |
| `SOBER_PBUF_INC` | 0 turns off registering the receive buffer ring for incremental consumption (`IOU_PBUF_RING_INC`, Linux 6.12 or later), so the ring uses fixed slots (for isolating problems; on by default) |
| `SOBER_TASK_WIN` | 0 turns off starting a connection task's shallow regions from the last pages of the task's area (for isolating problems; on by default) |
| `SOBER_MDWE` | 0 turns off the protection that gives up executable memory at startup (`PR_SET_MDWE`, Linux 6.6 and later). Use it when running under dynamic instrumentation such as valgrind (on by default) |
| `SOBER_MDWE_REPORT` | Non-zero prints the state of the protection above to standard error when main exits normally (for testing) |
| `SOBER_IO_TRACE` | 1 prints each worker's io_uring check to standard error |
| `SOBER_FLIGHT` | the path of the flight record (rt events are recorded only when set) |
| `SOBER_FLIGHT_EV` | the size of the flight record ring (log2, 8–24, default 16) |
| `SOBER_SCHED` | how a single worker orders the tasks (for tests) |
| `SOBER_SCHED_SEED` | the seed of the delays injected into the scheduler (for tests) |
| `SOBER_SCHED_TRACE` | 1 prints the scheduler events to standard error |
| `SOBER_CHAOS_SEED` | the seed of the failures injected into network sends, receives and accepts (for tests, 0 = none) |
| `SOBER_SEQ` | 0 runs the children of HTTP/2 streams the previous way (lazy children) (for testing; the default is the sequential task, until the previous way is removed) |
| `SOBER_PAR_STATS` | 1 counts the usage of each task and prints it to standard error |
| `SOBER_CONN_DUMP` | 1 prints, on each `task.Ledger()` read, the state of the connection tasks on each worker's deadline list (worker, fd, io_uring or epoll, deadline, wait kind) to standard error (for development: the record of a gate that finds a stalled connection) |
| `SOBER_MUX_POISON` | 1 fills each chunk returned to the pool (std/internal/mux) with 0xA5 (for development: a path that reads or sends a chunk after returning it shows up as corrupt bytes; scripts/unittest.sh sets it for the white-box std tests, fusecheck for its gather-send section) |
| `SOBER_DEPTH_REPORT` | when true, print the region depth measurement to standard error at main's normal exit |
| `SOBER_NOAES` / `SOBER_NOCLMUL` / `SOBER_NOMULX` / `SOBER_NOSHA` | 1 falls back from the CPU's AES-NI / PCLMULQDQ / MULX / SHA-NI (for comparison) |
| `SOBER_DATE_SEC` | fixes the clock of the Date line of HTTP responses at this value (epoch seconds; for tests. The Date in the guide's example outputs is fixed at 784111777) |

## Read by the standard library

| Variable | Package | Meaning |
| --- | --- | --- |
| `SOBER_NOAES` | std/crypto/aesgcm | the same as the runtime's (no AES-NI) |
| `SOBER_DUDECT` | std/internal/dudect | the number of constant-time statistical measurements (none when unset — for tests) |
| `SOBER_TLS_INTEROP` | std/internal/hsc | the directory of the TLS client interop net (scripts/tlsinterop.sh starts the Go servers and passes it — no connection when unset; for tests) |
| `SOBER_PG_ORACLE` | std/internal/pgwire | the config file of the real-PostgreSQL round-trip net (scripts/pgoracle.sh starts PostgreSQL 17 / 18 and passes it — no connection when unset; for tests) |
| `SOBER_DNS_FAKE` | std/net | the port of the fake DNS server for the name-resolution net (scripts/dnsinterop.sh passes it — no query when unset; for tests) |
| `SOBER_GATES_ALLOW_SKIP` | std/net, std/http/client | names of conditions to skip, separated by spaces. With `ipv6` and no IPv6 loopback (::1), the IPv6 tests print a `SKIP[ipv6]` line and skip; otherwise they run and fail (for tests; the same names as the gates use for checks they cannot run) |
| `SOBER_HTTP_INTEROP` | std/http/client | the directory of the HTTP client interop net (scripts/httpinterop.sh starts the Go net/http servers and passes it — no connection when unset; for tests) |
| `SOBER_QUICK_SEED` | std/quick | the seed of property-based tests (decimal — New / Named mix it in; 0 when unset. Change it to widen the search) |
| `SOBER_QUICK_TRIALS` | std/quick | the number of trials per Check (1 or more — falls back to Check's trials:, default 100) |
| `SOBER_TLS_TRACE_LIVE` | std/tls tests | the case name when retaking the TLS golden traces (for tests) |
