# Memory — running inside a memory limit without being killed

English | [日本語](memory.ja.md)

If you set a memory limit with cgroups, the kernel does not kill a Sober program. When memory runs short, one of four things happens:

- work that can be skipped is skipped (the result does not change)
- new work is refused
- the work waits for room
- that task ends with a stated cause

The memory limit is the only thing you set. No other setting is needed.

## 1. Choosing the memory limit

Set the memory limit with the cgroup's `memory.max` (`--memory` in Docker). Without one, physical memory is the limit.

The runtime subtracts the following from the memory limit and uses the rest as the overall limit:

- the process's memory at startup (the executable and so on)
- a 64 MiB margin (for main's allocations and the runtime's work)
- the amount kept per worker at all times (up to 6 MiB)

Work is admitted when the sum of reservations and of allocations beyond the reservations (the accounting) fits in the overall limit.

If the memory limit is too small to start listening, the program prints one line with the smallest memory limit it needs and exits with code 102 at startup. Restart with that value or a larger one. For a program with several listeners, the same line also gives the increment for each additional listener. The number of workers comes from the number of CPUs, so containers with many CPUs and a small memory limit hit this line most easily.

## 2. What happens when memory runs short

Each cause has exactly one treatment.

| Cause | Treatment | What you see |
|---|---|---|
| A bug in the code (a value out of range) | panic | a named panic (exit code 101) |
| Work that can be skipped (caches, parallelism) does not fit | it is not done; the result is the same | only performance and `task.Ledger()` |
| Work or input from outside (connections, streams) does not fit | refused at the entrance | a refusal to the peer and `shed` in `task.Ledger()` |
| Work that is expected to fit has no room right now | waits, under conditions | the wait counters (`waits`, `ceilWait`, and so on) |
| A limit was reached | that task ends with a stated cause | `RegionExceeded{cause}` (exit code 102) |

How to fix a task that reached a limit depends on the kind of limit:

- limits you can change (a pool's `budget:`, Serve's `conns:` and `budget:`, `region:`, the memory limit): raise the argument or the deployment value
- fixed limits of the implementation (main's 4 GiB region, the region depth, the machine stack): change the shape of the code, for example do not hold large data in main and turn recursion into a loop

The list of limits and the names of the causes are in [chapter 9 of the language specification](../spec/09-memory.ja.md) (Japanese).

## 3. How a server avoids being killed by outside input

`net.Serve` and `tls.Serve` also account the buffers the kernel keeps for each connection, at their upper bounds:

- on the io_uring path, a connection that is no longer armed for reading because its receive ring ran out is counted at the receive-buffer bound. On the epoll path, the reservation made when a connection is accepted already includes that bound
- a connection with a backlog of sends (for example a peer that does not read a large response) is counted at the send-buffer bound
- a connection that would not fit in the overall limit when counted is closed by the runtime and counted in `shed`

So peers that only open connections, peers that never read responses, and peers that keep sending cannot push the process past the memory limit; new connections are refused or answered. The number of connections counted at these bounds right now is in `task.Ledger()` as `rcvHeld` (receive) and `sndHeld` (send). `rcvHeld` does not count connections on the epoll path.

## 4. Reading the ledger

`task.Ledger()` returns the current accounting. The fields to watch in operation are:

| Field | Meaning |
|---|---|
| `cap` | the overall limit (bytes) |
| `used` | the accounted amount (the sum of the reservations of admitted work) |
| `shed` | refusals (cumulative) |
| `rcvHeld`, `sndHeld` | connections whose kernel buffers are counted at their bounds right now (`rcvHeld`: io_uring path only) |
| `borrowed` in `pools` | the current amount allocated beyond reservations |
| `borrowOver` | tasks that ended because an allocation beyond the reservation did not fit (cumulative) |

If `used` is close to `cap` and `rcvHeld` or `sndHeld` is high, peers that do not read or that keep sending are using the overall limit. If `shed` keeps growing, raise the memory limit or cap the number of connections with `conns:`.

## 5. Outside the guarantee

These are outside the guarantee:

- other processes in the same cgroup (the overall limit only subtracts this process's own memory)
- swap settings and kernel bugs
- `ulimit -v` and the overcommit setting (both show up as allocation failures, not as the OOM killer)
- large allocations in the main task (main's allocations are covered by the 64 MiB margin; handle large data in child tasks)
