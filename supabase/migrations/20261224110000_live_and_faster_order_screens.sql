-- =============================================================================
-- Migration: live updates and faster answers for order screens (Phase 4, step 3)
-- =============================================================================
-- 1. Every change to an order adds a line to order_events. Supabase Realtime now
-- announces those lines, so the screens of waiters and the kitchen refresh at
-- once. Realtime follows the table's Row Level Security: a person only hears
-- about branches whose orders they may see, and visitors hear nothing.
--
-- The screens also ask again by themselves every few seconds, so a missed
-- announcement is never lost work.
--
-- 2. Postgres can compile a big query before running it ("JIT"). For the menu
-- that cost about half a second to save nothing: 500 ms with it, 2 ms without,
-- measured on a small test menu. The two functions behind the menu, prices and
-- kitchen list now skip it.
--
-- Spec: docs/phase-4/ordering-and-kitchen-spec.md
-- =============================================================================
alter publication supabase_realtime add table public.order_events;

alter function authz.branch_menu(public.branches, timestamptz) set jit = off;
alter function authz.kitchen_list(public.branches, uuid) set jit = off;
