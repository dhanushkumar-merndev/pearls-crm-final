-- Phase 21d: a posted purchase can be edited; the stock change it makes is its own movement kind.
-- On its own file: a new enum value can't be used inside the transaction that adds it.
alter type public.stock_move_kind add value if not exists 'purchase_edit';
