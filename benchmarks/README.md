# In-memory structural validation

Run `zig build bench -Doptimize=ReleaseSafe > samples.csv` twice on Linux x86_64. Each file retains the first validation followed by 1,000 sequential warm samples in nanoseconds. The first call includes initial page touches. This is neither a cold storage test nor an HTTP benchmark.

At 5b6689a with Zig 0.15.2 on an AMD EPYC 9V74 cloud guest (two CPU quota, concurrency one), the 1,240-byte embedded minimal fixture used 32 KiB of caller scratch. This measures the structural pass including layout and hashes, with no compressed frames. Percentiles use nearest ranks.

|Run|First ns|Warm p50 ns|p95 ns|p99 ns|
|---|---:|---:|---:|---:|
|minimal.csv|43083|4968|5558|56653|
|minimal-repeat.csv|198332|5068|6350|35352|

The guest was shared with other work. Tail variability and fixture size preclude a performance target. Peak RSS, range retrieval, large documents, mobile and ZIP comparisons remain unmeasured.

## Indexed exercise lookup

Run `zig build bench -Doptimize=ReleaseSafe -- exercise` twice. Each CSV separates opening the 9,456-byte synthetic document from the first query and 1,000 subsequent queries. Each query starts with an empty 64 KiB arena, reuses the reader's 16 KiB decoded cache and 256 KiB scratch buffer, resolves printed page 7, scopes problem 1 to its first boundary and loads the instructions, subparts and figure reference. Media bytes are excluded. The source is an in-memory range adapter. Request and byte counts measure what crosses that adapter. Arena usage excludes the directory, cache, scratch, stack and allocator overhead. These timings include cloud CPU scheduling noise and exclude network and disk latency.

The two exercise-8 runs on the Linux x86_64 AMD EPYC 9V74 guest used Zig 0.15.2 with a two-CPU quota. Opening took two reads and 4,096 bytes, followed by 20 reads and 2,856 bytes per query. The eight cache slots evicted the working set even though the cache had spare bytes. Every repeated query incurred the same 20 reads. The arena used 7,768 bytes.

The exercise-32 runs used the same setup with 32 slots. Increasing the slot count adds 576 bytes of fixed metadata per reader on x86_64. It leaves the caller's cache byte budget unchanged. Opening and the first query transferred the same number of bytes as before. All 2,000 repeats used zero source reads. This fixture fits in cache. Larger working sets can still evict entries.

| Slots and run | Repeat p50 (µs) | p95 (µs) | p99 (µs) | Source reads per repeat |
|---|---:|---:|---:|---:|
| 8 A | 31.406 | 1217.795 | 3085.429 | 20 |
| 8 B | 32.778 | 562.309 | 1579.920 | 20 |
| 32 A | 25.548 | 184.302 | 531.774 | 0 |
| 32 B | 26.329 | 217.781 | 1426.272 | 0 |

Percentiles use nearest ranks. Timings vary substantially between runs. The observed reduction in range requests is the regression criterion. Run the eight-slot version from commit bdaf4b5 to reproduce the baseline.

## Registered synthetic PDF worker

Run `zig build install ingest` in Debug, then `bun benchmarks/ingest.ts` twice on Linux. Each run starts 101 fresh processes serially on the same one-page Roman PDF. Iteration zero is the first process, with no attempt to flush kernel caches. The next 100 samples include process startup, decoding, conversion, validation and stdout capture. Docker startup and the separate CLI check are excluded. The harness requires identical nonempty bytes within each run. Each draft was 2,184 bytes. Bun 1.4.5 reports child peak RSS in bytes.

Zig 0.15.2, AMD EPYC 9V74 guest with two CPUs of quota, shared load. Before runs used the worker built at 05c6873 with three Debug allocator buffers. After runs used 49a9181 plus the anonymous mapping change. The PDF crop changes between revisions are outside this text-only path. Each run reports nearest ranks and maximum child RSS over the 100 repeats.

| Debug run | First ms | p50 ms | p95 ms | p99 ms | Drafts/s | Peak RSS bytes |
|---|---:|---:|---:|---:|---:|---:|
| before 1 | 2805.56 | 616.67 | 2940.79 | 3604.31 | 1.12 | 422002688 |
| before 2 | 556.52 | 294.42 | 844.22 | 1286.52 | 2.62 | 422002688 |
| after 1 | 157.60 | 40.52 | 157.31 | 210.91 | 17.76 | 30547968 |
| after 2 | 78.61 | 19.00 | 39.69 | 60.50 | 44.36 | 30564352 |

The worker reserves the same 388 MiB of address space in both cases. Avoiding eager initialization reduced resident memory on this tiny input. Concurrent build activity and variable guest load limit timing comparisons. These measurements do not predict production throughput, ReleaseSafe behavior or large-book memory use.

## USearch recall

Run `zig build bench-vector -Doptimize=ReleaseSafe` twice after the native USearch build. Zig 0.15.2 on the same AMD EPYC 9V74 guest, two CPU quota, one serial caller. Seed 12345 generates 1,024 vectors of dimension 32 and 101 independent queries. Exact f64 cosine over the f32 inputs supplies the ten nearest keys. USearch uses cosine with connectivity 16 and expansions 64 and 40. Load time includes digest verification and in-memory reconstruction. The CSV records iteration zero separately. The following statistics use queries 1–100 with nearest-rank percentiles. Query times exclude exact scoring. Throughput divides query count by summed search time.

| Run | Recall@10 | Bytes | Load ms | p50 µs | p95 µs | p99 µs | Queries/s |
|---|---:|---:|---:|---:|---:|---:|---:|
| float32 1 | .989 | 283332 | 1.552 | 18.627 | 31.957 | 261.826 | 37788 |
| float32 2 | .989 | 283332 | .668 | 18.457 | 25.908 | 99.327 | 40996 |
| float16 1 | .989 | 217796 | 1.143 | 18.317 | 57.595 | 147.467 | 41404 |
| float16 2 | .989 | 217796 | .579 | 18.106 | 20.150 | 47.711 | 52793 |
| int8 1 | .954 | 185028 | .823 | 18.818 | 41.171 | 119.407 | 42678 |
| int8 2 | .954 | 185028 | .485 | 20.090 | 243.950 | 995.749 | 15450 |

Synthetic nearest-neighbor recall cannot predict curriculum relevance or the optimal precision for Vertex embeddings. Tail times varied significantly on the shared guest.
