# In-memory structural validation

Run `zig build bench -Doptimize=ReleaseSafe > samples.csv` twice on Linux x86_64. Each file retains the first validation followed by 1,000 sequential warm samples in nanoseconds. The first call includes initial page touches. This is neither a cold storage test nor an HTTP benchmark.

At 5b6689a with Zig 0.15.2 on an AMD EPYC 9V74 cloud guest (two CPU quota, concurrency one), the 1,240-byte embedded minimal fixture used 32 KiB of caller scratch. This measures the structural pass including layout and hashes, with no compressed frames. Percentiles use nearest ranks.

|Run|First ns|Warm p50 ns|p95 ns|p99 ns|
|---|---:|---:|---:|---:|
|minimal.csv|43083|4968|5558|56653|
|minimal-repeat.csv|198332|5068|6350|35352|

The guest was shared with other work. Tail variability and fixture size preclude a performance target. Peak RSS, range retrieval, large documents, mobile and ZIP comparisons remain unmeasured.
