# Architecture rules

- Keep audit fixes within existing customer/admin features; do not change native build, authentication transport, push transport or diagnostics for unrelated usability work.
- Persist checkout-specific recipient information on the order, independent of mutable profile contact data, to preserve the original delivery instructions.
- Treat a write as successful only when its error is absent and its persisted record is returned; retain failed items and drafts for retry.
- Keep reliability calculations in shared pure helpers with focused tests, and reuse booking/delivery detail renderers across customer and admin views.
- Customer repair decisions must update the order and status history atomically in an authenticated owner-checked database function.- Persist every non-empty J+M vehicle parts result in a durable snapshot table (never auto-expired) and serve it, by vehicle then shared engine ID, when the J+M daily quota blocks live fetches.
- Fetch pipeline dashboard metrics through an admin-checked aggregate function with one grouped scan and bounded activity; prevent overlapping and hidden-tab refreshes to avoid query amplification.
- Backend functions that act with full data access identify their caller through `supabase/functions/_shared/caller.ts` (admin, signed-in user, or the database's internal secret header from `public.internal_call_headers()`); the public key alone is never accepted, because it ships in the app.
- Database backups are written per table in bounded text chunks with a manifest written last, so the function never holds the whole database in memory.
