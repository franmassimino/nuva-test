# Exclusion Constraint — How the No-Overlap Guarantee Works

This document explains the PostgreSQL exclusion constraint added in
`prisma/migrations/20260304201011_add_no_overlap_constraint/migration.sql`,
why it was implemented this way, and what guarantees it provides.

---

## The problem it solves

Two concurrent requests arrive at the same millisecond for the same room and the same time slot. Without a DB-level constraint, both requests would:

1. Check "is this slot free?" → both see it's free
2. Both insert a reservation

Result: double-booking. This is a classic TOCTOU (time-of-check / time-of-use) race condition. Application-level checks — no matter how carefully written — cannot prevent this when multiple processes or connections are involved.

The exclusion constraint moves the enforcement to PostgreSQL itself, where it's handled atomically during the `INSERT`.

---

## The SQL, line by line

```sql
CREATE EXTENSION IF NOT EXISTS btree_gist;

ALTER TABLE "reservations"
  ADD CONSTRAINT "reservations_no_overlap"
  EXCLUDE USING gist (
    "room_id" WITH =,
    tsrange("start_time", "end_time") WITH &&
  )
  WHERE (status IN ('HOLD', 'CONFIRMED'));
```

### `CREATE EXTENSION IF NOT EXISTS btree_gist`

PostgreSQL's exclusion constraints work through **GiST indexes** (Generalized Search Tree). GiST natively understands geometric and range types, but not plain scalar types like `TEXT` or `UUID`.

`btree_gist` is a standard PostgreSQL extension that teaches GiST how to index btree-compatible types (integers, text, UUIDs, etc.). Without it, mixing `room_id` (text) and a range type in the same GiST index is not possible — the constraint would fail to be created.

It's a bundled extension, ships with every standard PostgreSQL installation, no separate install needed.

### `EXCLUDE USING gist (...)`

An **exclusion constraint** is a generalization of a unique constraint.

A unique constraint says: _no two rows can have the same value for column X_.

An exclusion constraint says: _no two rows can satisfy condition X simultaneously_ — where the condition can be any operator, not just equality.

`USING gist` tells PostgreSQL to back this constraint with a GiST index, which is required for range-type operators.

### `"room_id" WITH =`

For any two rows that the constraint compares, their `room_id` must be **equal** (`=`) for the constraint to apply. In plain English: the conflict check only runs between reservations in the **same room**. Two reservations in different rooms can overlap freely.

### `tsrange("start_time", "end_time") WITH &&`

`tsrange(start, end)` creates a **timestamp range** — a first-class PostgreSQL type representing an interval between two points in time.

`&&` is the **overlap** operator for ranges. It returns `true` if two ranges share any point in time.

So this says: flag a conflict if two reservations in the same room have time ranges that overlap.

**Example:**
```
Reservation A: [10:00, 11:00)
Reservation B: [10:30, 11:30)

tsrange overlap: YES → constraint violation → INSERT rejected
```

```
Reservation A: [10:00, 11:00)
Reservation B: [11:00, 12:00)

tsrange overlap: NO (ranges are adjacent, not overlapping) → both allowed
```

> `tsrange` by default creates a **half-open interval** `[start, end)` — includes start, excludes end. This means back-to-back reservations (11:00–12:00 after 10:00–11:00) are allowed without conflict.

### `WHERE (status IN ('HOLD', 'CONFIRMED'))`

This makes the constraint **conditional** (also called a partial constraint). It only applies to rows where `status` is `HOLD` or `CONFIRMED`.

Rows with `status = 'CANCELLED'` or `status = 'EXPIRED'` are **invisible to the constraint** — they don't participate in the conflict check and don't block the slot.

This is the key business rule: a cancelled or expired reservation frees the slot so someone else can book it.

---

## How it interacts with the lazy expiry

The service expires stale HOLDs inside the same `$transaction` as the new insert:

```
$transaction:
  1. UPDATE reservations SET status = 'EXPIRED'
     WHERE room_id = ? AND status = 'HOLD' AND hold_expires_at < NOW()

  2. INSERT INTO reservations (...) VALUES (...)
     ← constraint fires here
```

Because the expiry (`UPDATE`) runs first within the same transaction, those rows flip to `EXPIRED` before the `INSERT` triggers the constraint check. The constraint's `WHERE` clause then excludes them, freeing the slot for the new reservation — all atomically.

If the expiry were outside the transaction:

```
-- Thread A                      -- Thread B
expireHolds()                    expireHolds()
                                 -- both see holds as still active here
insert()  ← conflict?           insert()  ← conflict?
```

Race condition is back. The atomicity of `$transaction` is what makes the lazy expiry safe.

---

## What happens when the constraint fires

PostgreSQL raises an error. Prisma surfaces it as `PrismaClientKnownRequestError`. The error message contains the constraint name (`reservations_no_overlap`), which is what the service detects:

```typescript
function isExclusionConstraintError(err: unknown): boolean {
  return (
    err instanceof Prisma.PrismaClientKnownRequestError &&
    err.message.includes('reservations_no_overlap')
  )
}
```

This translates to a `ConflictError('SLOT_CONFLICT', ...)` which the error handler maps to a `409` response. The Prisma error never reaches the client.

---

## Why not just use a unique constraint?

A unique constraint works on exact equality. You could do:

```sql
UNIQUE (room_id, start_time, end_time)
```

But this only catches reservations with **identical** start and end times. A reservation for 10:00–11:00 would not conflict with 10:30–11:30, even though they overlap. Unique constraints cannot express "overlapping ranges" — that requires the range operator `&&`, which only exclusion constraints support.

---

## Why not enforce this in application code?

```typescript
// Seemingly safe check
const existing = await prisma.reservation.findFirst({
  where: {
    roomId,
    status: { in: ['HOLD', 'CONFIRMED'] },
    startTime: { lt: endTime },
    endTime: { gt: startTime },
  },
})
if (existing) throw new ConflictError(...)

// Then insert
await prisma.reservation.create(...)
```

This has a race condition. Between the `findFirst` and the `create`, another concurrent request can pass the same check and also insert. Both succeed, double-booking occurs.

The only way to close this gap without a DB constraint is to use advisory locks or serializable transactions — both significantly more complex to implement correctly. The exclusion constraint achieves the same guarantee with a single declaration, enforced by the database engine itself.

---

## Why a separate migration?

Prisma generates migration SQL from schema diffing. It does not support exclusion constraints in the schema DSL — there's no `@@exclude` directive. So the constraint can't be declared in `schema.prisma` and must be added as raw SQL.

The cleanest approach is a dedicated migration:

1. First migration (`add_reservations`): Prisma-generated — creates the tables and enum from the schema diff
2. Second migration (`add_no_overlap_constraint`): hand-written — adds the extension and constraint

Using `prisma migrate dev --create-only` generates the migration file without applying it, allowing the SQL to be written manually before running `prisma migrate dev` to apply it. This keeps the Prisma migration history intact and consistent.

---

## Verifying the constraint exists

```bash
# Connect to the DB
psql $DATABASE_URL

# List constraints on the reservations table
\d reservations

# Expected output includes:
# "reservations_no_overlap" EXCLUDE USING gist (room_id WITH =, tsrange(start_time, end_time) WITH &&) WHERE (status = ANY (ARRAY['HOLD'::"ReservationStatus", 'CONFIRMED'::"ReservationStatus"]))
```
