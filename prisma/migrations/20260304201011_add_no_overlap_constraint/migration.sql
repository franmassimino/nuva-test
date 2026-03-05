-- Enable extension required for range-based exclusion constraints
CREATE EXTENSION IF NOT EXISTS btree_gist;

-- Exclusion constraint: prevents double-booking for HOLD or CONFIRMED slots.
-- CANCELLED and EXPIRED reservations do not block the slot (conditional constraint).
ALTER TABLE "reservations"
  ADD CONSTRAINT "reservations_no_overlap"
  EXCLUDE USING gist (
    "room_id" WITH =,
    tsrange("start_time", "end_time") WITH &&
  )
  WHERE (status IN ('HOLD', 'CONFIRMED'));
