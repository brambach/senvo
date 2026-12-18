# Storage and filtering benchmark

Run `./Scripts/benchmark.sh` from the source checkout with Swift and the SQLite development library available. The script compiles the storage, mail and filtering sources with `-O -whole-module-optimization` into `.build/bench`. The benchmark lives outside the app and Swift package targets. It uses temporary SQLite databases and needs no network, credentials or real mail.

## Cloud baseline

The following measurements are in milliseconds on x86-64 Linux with Swift 6.2.1 and SQLite. Seed is one initial save into a new, empty database. Other columns report the median of five invocations. The benchmark validates the loaded and filtered result counts.

| Threads | Seed | Reopen | Draft edit | Star | Inbox | One account, unread | Search |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 750 | 8.62 | 7.50 | 0.07 | 0.28 | 1.04 | 0.07 | 4.24 |
| 1,500 | 17.01 | 15.87 | 0.15 | 0.54 | 2.25 | 0.15 | 8.14 |
| 50,000 | 731.03 | 559.82 | 6.31 | 19.60 | 141.18 | 7.70 | 276.58 |

- Each dataset has three accounts and one draft. Gmail thread IDs recur across accounts. Every thread contains a single synthetic message with a 258-byte plain-text body, a deterministic date and no attachments.
- Reopen creates a new connection and decodes all rows after the database has just been written. The OS file cache is warm. Draft and star include one change plus the database save.
- Inbox filters and sorts the entire fixture in memory. One account, unread selects roughly one fifteenth of all messages. Search matches “agenda” in one seventh of message bodies, using the app's local matching and sorting code.
- The 50,000-row fixture intentionally bypasses normal cache limits. Filtering and sorting at this size could stall a foreground interaction. Keep the active cache bounded and use paged queries or an index before expanding it. Avoid repeating a full search on every keystroke at this scale.

## Verification on Apple hardware

These figures measure core operations in a cloud process. Cold launch, scrolling, input latency, battery use, total app memory and model performance remain unmeasured. Repeat on a release build with Instruments, recording median and p95 over repeated trials. Include slow networks, three accounts, long threads, attachment-heavy drafts and repeated voice turns. Check the open-to-inbox target of one second separately from the database timings. Inspect the main thread during search, transitions and saves, and compare memory before and after repeated voice turns.
