# Practical audit repairs

## Database performance and running costs
- [x] Measure scoped credits, database load, indexes and scheduled work.
- [x] Apply and verify targeted optimizations without deleting data or changing freshness.
- [x] Report before/after query measurements and cost reductions requiring user approval; details in docs/DATABASE_OPTIMIZATION.md.

- [x] Reliable checkout, delivery/contact persistence, partial success and EPC submissions.
- [x] Confirmed repair decisions and cancellation without overwriting service notes.
- [x] Service booking details/history/year and consistent back navigation.
- [x] Customer/admin contact and booking/delivery details; expandable notifications.
- [x] Chat draft preservation and initialization errors; fresh tow location and readable status/contact.
- [x] Scheduler date filtering, archive pagination, maintenance time/km status; mechanic workflow left unchanged.
- [x] EPC selection/search/photo behavior; actual AI image parts, no automatic reservation; authenticated inquiry.
- [x] Explicit loading/error/retry states across audited customer pages.
- [x] Four focused regression cycles (51 tests each), complete suite (93 tests), authenticated booking/EPC checks at phone and desktop sizes; live AI text response and schema/grant confirmation.

Verification limits: real purchase submission, repair approval, device GPS acquisition and image analysis were not exercised end-to-end; no customer orders or repair states were changed for testing. Native builds were not produced.

Excluded: mechanic dashboard/tasks/account management; native configuration, authentication implementation, push transport and OBD.

## Server-side audit fixes (no app update needed)
- [x] Nightly database backup runs again; verified 36 tables / 117 777 rows.
- [x] Customers cannot change their own account type, approval status or discount; verified as a customer.
- [x] Caller verification on send-push, cleanup-orders, customer-email, dispatch-jm-order, notify-admin, service-status-notify, db-backup; verified 401/403.
- [x] Stock vehicle sync moved to Firecrawl v2; verified 27 vehicles synced.
- [x] Weekly order cleanup runs again and only moves finished orders older than 7 days into the Vyřízené archive; nothing is deleted. Verified: 200, archived 0.
- [x] Nightly part-name and photo enrichment jobs run again; verified 200 with the internal key.
- [x] Caller verification on all remaining maintenance functions (27 functions + price-sync, bulk-price-sync, scrape-vehicles, jm-proxy non-read actions); every scheduled job sends the internal key. Verified 401 for the public key, 403 for a customer, 200 for scheduled runs.
- [x] Server-side order price check: lower-than-catalog price is replaced by the catalog price, double VAT corrected, customers cannot set status, admin note or quantity below 1, nor edit an order beyond cancelling it. Verified by a self-reverting database test.
- [ ] Not verified: a successful admin call of the secured functions from the installed app (needs an admin sign-in).
- [ ] Waits on user: Firebase key for Android notifications.
