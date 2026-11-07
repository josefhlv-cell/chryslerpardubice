# Database optimization — 2026-11-07

## Financial baseline

Recording window: 2026-10-25 00:00 UTC to 2026-11-07 17:50 UTC (last day partial).
Returned usage is complete for the lookup, but recording can lag actual activity.
These are **requested credits**, not cash payments or reconciled deductions.

| Item | Measured quantity | Requested credits |
|---|---:|---:|
| Large database compute | 56.08 instance-hours | 34.731466 |
| Database storage | 224.32 GB-hours | 0.192054 |
| Functions | 58,267 invocations | 0.582670 |
| Network egress | 0.706357 GB | 0.317860 |
| File storage | 22.394711 GB-hours | 0.003221 |
| AI gateway | Token quantities unavailable | 1.436331 |
| Build/monitoring | Quantities unavailable | 9.000000 |

Runtime total excluding build/monitoring: 37.263602 requested credits.
All returned categories: 46.263602 requested credits.
Cloud-meter records in this result end October 31; this does not establish that subsequent runtime was free or inactive.

Current pre-allowance quotes: Large 0.309660 credits/hour; Medium 0.165184 credits/hour.
Quotes do not reprice historical usage. Faster queries do not change the instance-hour rate.

## Measured load and storage

- Database up, no restarts or exhaustion alerts; memory 9–10%, connections 12–15/160, disk 16%.
- Database size 1.65–1.66 GB; WAL 80 MB.
- cron.job_run_details: 985,226 rows since March 8, about 1,272 MB including indexes.
- auto_pipeline_queue: 175,330 rows; zero pending during inspection.
- 29 active scheduled jobs, including three every minute and several every five minutes.
- Recent cron history only covered approximately one hour despite a 24-hour filter; enqueue timing is not external function completion timing.
- Statistics-reset time unavailable. Index scans of zero are not evidence an index is never needed.

## Applied changes

1. Partial covering index for missing-price candidates, preserving source filters, retry ceiling, and pricing behavior.
2. Admin-only `admin_pipeline_summary`: one grouped queue scan, three bounded latest-result/error lookups, recent activity capped at 25; explicit authenticated execute grant, anon denied, server-side admin role check.
3. Pipeline dashboard consumes one RPC instead of 22 requests, preserves 30-second visible refresh, stops hidden-tab refreshes, prevents overlap, retains prior data on errors.
4. Supporting indexes for latest per-type processing, failures and recent activity.
5. Removed four exactly duplicated indexes: idx_parts_new_oem, idx_parts_new_oem_number, idx_parts_new_compatible_vehicles, idx_api_cache_lookup. Equivalent unique/GIN indexes retained. Removed indexes previously occupied approximately 9 MB; new indexes also occupy space, so no billed-storage savings claimed.
6. A trial trigram cross-reference index did not improve the representative query (5.23 → 5.30 ms, sequential scan retained); removed it rather than retaining unnecessary write overhead. Extension remains installed, without an associated cross-reference index.

No records deleted, jobs paused/rescheduled, pricing rules changed, or J+M snapshots expired. Native build, auth/push transport, diagnostics, and mechanic features unchanged.

## Verification

- Same missing-price query: 26.009 → 0.405 ms; 2,515 → 96 shared buffer hits; new index-only scan.
- Same authenticated queue data: 22 requests → 1; three browser comparisons: 2,081 → 178 ms, 2,109 → 192 ms, 2,034 → 172 ms. This is a short controlled check, not a production load benchmark.
- Persisted counts match rendered summary: categorize done 1; fetch_price done 120,188 / failed 1,927; match_compat done 53,214; recent records 25.
- Covering aggregate remains one sequential scan (approximately 74 ms in sampled plan), rather than wrapping repeated scans in an RPC.
- Exact OEM lookup still uses retained unique index: sampled 0.157 ms.
- Admin RPC HTTP 200; anon has no EXECUTE privilege. No non-admin customer session was used; role rejection reviewed in function definition, not exercised end-to-end.
- Desktop/mobile browser checks, no page errors. Four focused cycles, 11 tests per cycle; complete suite 97/97.
- Preview build logs report build OK.

## Largest remaining cost drivers — approval required

1. **Compute size:** Large dominates recorded running credits. Current load has headroom, but a momentary snapshot does not establish safe sizing for nightly imports. Observe a representative nightly workload before proposing Large → Medium; actual savings depend on billed hours and applicable rates. Instance size unchanged.
2. **Scheduled work:** permanent empty-queue polling and duplicate warming/digest/cleanup schedules warrant event-driven redesign and dependency testing. Merely adding WHERE EXISTS still polls the database and cannot establish fewer active hours. No schedule changed or notification removed.
3. **Cron history:** agree retention and export/recovery before deleting any history. Deleted rows do not necessarily reduce allocated/billed disk; measure afterward. Application audit/order data and durable J+M snapshots must not be part of cleanup.

Compare running usage after recording catches up in Workspace settings → Plans & credit usage → Usage details. Credit savings are not yet measured. Web dashboard changes require publication; installed applications require a new build to receive the frontend request reduction. Database indexes and RPC are already applied.

Workflow: database-optimization skill. Supplemental cost-optimization skill body was unavailable; financial baseline and database workflow remained available and were followed.