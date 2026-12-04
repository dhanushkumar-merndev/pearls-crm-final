-- Phase 21c: payment receipts get their own number series (RCPT/26-27/1). On its own file: a new
-- enum value can't be used inside the transaction that adds it.
alter type public.series_key add value if not exists 'payment_receipt';
