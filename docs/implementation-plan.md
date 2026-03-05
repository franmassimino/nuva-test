# Implementation Plan — Reservation System

> Based on `_bmad-output/planning-artifacts/architecture.md`

---

> **Conventions:** All naming, response shapes, error codes, and anti-patterns are fully specified in [`_bmad-output/planning-artifacts/architecture.md`](../_bmad-output/planning-artifacts/architecture.md) under _Implementation Patterns & Consistency Rules_. Read that section before writing any code.

---

## Part 1 — Migration and Prisma schema

### To-do
- [ ] Add `ReservationStatus` enum to schema
- [ ] Add `Room` model to schema
- [ ] Add `Reservation` model to schema
- [ ] Run `npm run db:migrate` to generate the base migration
- [ ] Edit the generated SQL: add `btree_gist` extension and exclusion constraint

### 1.1 — Edit `prisma/schema.prisma`

Add after the existing `Record` model:

```prisma
enum ReservationStatus {
  HOLD
  CONFIRMED
  CANCELLED
  EXPIRED
}

model Room {
  id           String        @id @default(uuid())
  name         String
  createdAt    DateTime      @default(now()) @map("created_at")
  reservations Reservation[]

  @@map("rooms")
}

model Reservation {
  id            String            @id @default(uuid())
  roomId        String            @map("room_id")
  userId        String            @map("user_id")
  startTime     DateTime          @map("start_time")
  endTime       DateTime          @map("end_time")
  status        ReservationStatus @default(HOLD)
  holdExpiresAt DateTime          @map("hold_expires_at")
  createdAt     DateTime          @default(now()) @map("created_at")
  room          Room              @relation(fields: [roomId], references: [id])

  @@map("reservations")
}
```

> **Note:** Do not add `@@unique` or exclusion index directives here — Prisma does not support exclusion constraints. That constraint is added manually in the migration SQL.

### 1.2 — Generate and edit the migration

```bash
npm run db:migrate
# When prompted for a name: add_reservations
```

This generates `prisma/migrations/<timestamp>_add_reservations/migration.sql`. **Edit that file** and add at the **top**, before any `CREATE TABLE`:

```sql
-- Enable extension required for range-based exclusion constraints
CREATE EXTENSION IF NOT EXISTS btree_gist;
```

And add at the **bottom**, after the last `CREATE TABLE`:

```sql
-- Exclusion constraint: prevents double-booking for HOLD or CONFIRMED slots.
-- CANCELLED and EXPIRED reservations do not block the slot (conditional constraint).
ALTER TABLE "reservations"
  ADD CONSTRAINT "reservations_no_overlap"
  EXCLUDE USING gist (
    "room_id" WITH =,
    tsrange("start_time", "end_time") WITH &&
  )
  WHERE (status IN ('HOLD', 'CONFIRMED'));
```

Apply the migration:

```bash
npm run db:migrate
```

> Prisma will detect the migration file already exists. If you edited it before the first run, it will apply it in full. If not, reset and re-run.

### 1.3 — Regenerate the Prisma client

```bash
npm run db:generate
```

### Validation — Part 1

```bash
# Server must start cleanly
npm run dev

# Connect to Postgres and verify the constraint exists
# psql $DATABASE_URL -c "\d reservations"
# Expected: "reservations_no_overlap EXCLUDE USING gist ..."

# Verify Prisma client has the new models — prisma.room and prisma.reservation
# should autocomplete in the IDE after db:generate
```

---

## Part 2 — Typed domain error classes

### To-do
- [ ] Create `src/middleware/errors.ts` with domain error classes
- [ ] Update `src/middleware/errorHandler.ts` to handle `AppError`

### 2.1 — Create `src/middleware/errors.ts`

```typescript
export class AppError extends Error {
  constructor(
    public readonly statusCode: number,
    public readonly code: string,
    message: string,
  ) {
    super(message)
    this.name = this.constructor.name
  }
}

export class ConflictError extends AppError {
  constructor(code: 'SLOT_CONFLICT' | 'HOLD_EXPIRED' | 'INVALID_TRANSITION', message: string) {
    super(409, code, message)
  }
}

export class NotFoundError extends AppError {
  constructor(code: 'RESERVATION_NOT_FOUND' | 'ROOM_NOT_FOUND', message: string) {
    super(404, code, message)
  }
}

export class ValidationError extends AppError {
  constructor(message: string) {
    super(422, 'VALIDATION_ERROR', message)
  }
}
```

### 2.2 — Replace `src/middleware/errorHandler.ts`

```typescript
import { Request, Response, NextFunction } from 'express'
import { ZodError } from 'zod'
import { AppError } from './errors.js'

export function errorHandler(
  err: unknown,
  _req: Request,
  res: Response,
  _next: NextFunction,
): void {
  // Typed domain errors — ConflictError, NotFoundError, ValidationError
  if (err instanceof AppError) {
    res.status(err.statusCode).json({
      error: {
        code: err.code,
        message: err.message,
      },
    })
    return
  }

  // Zod validation errors — always VALIDATION_ERROR
  if (err instanceof ZodError) {
    res.status(422).json({
      error: {
        code: 'VALIDATION_ERROR',
        message: err.errors.map((e) => `${e.path.join('.')}: ${e.message}`).join(', '),
      },
    })
    return
  }

  // Unexpected error — never expose internal details
  console.error(err)
  res.status(500).json({
    error: {
      code: 'INTERNAL_ERROR',
      message: 'An unexpected error occurred',
    },
  })
}
```

> **Note on `ApiError` in `src/types/index.ts`:** The existing type has shape `{ error: string }` which no longer matches. Leave it as-is — it's used by the existing records route and we're not touching that.

### Validation — Part 2

```bash
npm run dev
# Must start without TypeScript errors

# Verify the new error handler shape — POST to /records with missing required field
curl -s -X POST http://localhost:3000/records \
  -H "Content-Type: application/json" \
  -d '{}' | jq .
# Expected: { "error": { "code": "VALIDATION_ERROR", "message": "name: Required" } }
```

---

## Part 3 — `reservationService.ts`

### To-do
- [ ] Define `CreateReservationSchema` with Zod (including `endTime > startTime` refinement)
- [ ] Implement `createReservation(input)` — lazy expiry + transaction
- [ ] Implement `confirmReservation(id)` — expiry check + state machine
- [ ] Implement `cancelReservation(id)` — state machine

### 3.1 — Create `src/services/reservationService.ts`

```typescript
import { z } from 'zod'
import { Prisma } from '@prisma/client'
import { prisma } from '../db/prisma.js'
import { ConflictError, NotFoundError } from '../middleware/errors.js'

// ---------------------------------------------------------------------------
// Zod schemas — validation lives in the service, never in the route
// ---------------------------------------------------------------------------

export const CreateReservationSchema = z
  .object({
    roomId: z.string().uuid(),
    userId: z.string().uuid(),
    startTime: z.string().datetime(),
    endTime: z.string().datetime(),
  })
  .refine((data) => new Date(data.endTime) > new Date(data.startTime), {
    message: 'endTime must be after startTime',
    path: ['endTime'],
  })

export type CreateReservationInput = z.infer<typeof CreateReservationSchema>

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

const HOLD_DURATION_MS = 15 * 60 * 1000 // 15 minutes

function isExclusionConstraintError(err: unknown): boolean {
  return (
    err instanceof Prisma.PrismaClientKnownRequestError &&
    err.message.includes('reservations_no_overlap')
  )
}

// ---------------------------------------------------------------------------
// Service
// ---------------------------------------------------------------------------

export const reservationService = {
  async createReservation(rawInput: unknown) {
    // Step 1: Validate input — Zod throws ZodError on failure, errorHandler catches it
    const input = CreateReservationSchema.parse(rawInput)

    const startTime = new Date(input.startTime)
    const endTime = new Date(input.endTime)

    // Step 2: Verify room exists — explicit check before opening a transaction
    const room = await prisma.room.findUnique({ where: { id: input.roomId } })
    if (!room) {
      throw new NotFoundError('ROOM_NOT_FOUND', 'Room not found')
    }

    // Step 3: Atomic transaction — expiry sweep MUST be inside the same transaction as insert
    try {
      return await prisma.$transaction(async (tx) => {
        // Step 3a: Expire stale HOLDs for this room
        await tx.reservation.updateMany({
          where: {
            roomId: input.roomId,
            status: 'HOLD',
            holdExpiresAt: { lt: new Date() },
          },
          data: { status: 'EXPIRED' },
        })

        // Step 3b: Insert the new reservation
        return tx.reservation.create({
          data: {
            roomId: input.roomId,
            userId: input.userId,
            startTime,
            endTime,
            status: 'HOLD',
            holdExpiresAt: new Date(Date.now() + HOLD_DURATION_MS),
          },
        })
      })
    } catch (err) {
      // Step 3c: Exclusion constraint violation → slot is taken
      if (isExclusionConstraintError(err)) {
        throw new ConflictError('SLOT_CONFLICT', 'The room is already booked for the requested time range')
      }
      throw err
    }
  },

  async confirmReservation(id: string) {
    // Step 1: Verify the reservation exists
    const reservation = await prisma.reservation.findUnique({ where: { id } })
    if (!reservation) {
      throw new NotFoundError('RESERVATION_NOT_FOUND', 'Reservation not found')
    }

    // Step 2: If the hold has expired, update to EXPIRED and reject
    if (reservation.holdExpiresAt < new Date()) {
      await prisma.reservation.update({ where: { id }, data: { status: 'EXPIRED' } })
      throw new ConflictError('HOLD_EXPIRED', 'The hold has expired and can no longer be confirmed')
    }

    // Step 3: Only a HOLD can be confirmed
    if (reservation.status !== 'HOLD') {
      throw new ConflictError(
        'INVALID_TRANSITION',
        `Cannot confirm a reservation with status ${reservation.status}`,
      )
    }

    // Step 4: Confirm
    return prisma.reservation.update({ where: { id }, data: { status: 'CONFIRMED' } })
  },

  async cancelReservation(id: string) {
    // Step 1: Verify the reservation exists
    const reservation = await prisma.reservation.findUnique({ where: { id } })
    if (!reservation) {
      throw new NotFoundError('RESERVATION_NOT_FOUND', 'Reservation not found')
    }

    // Step 2: Cannot cancel what is already terminal
    if (reservation.status === 'CANCELLED' || reservation.status === 'EXPIRED') {
      throw new ConflictError(
        'INVALID_TRANSITION',
        `Cannot cancel a reservation with status ${reservation.status}`,
      )
    }

    // Step 3: Cancel
    return prisma.reservation.update({ where: { id }, data: { status: 'CANCELLED' } })
  },
}
```

### Validation — Part 3

```bash
npm run dev
# TypeScript must compile clean — in particular:
# - prisma.room.findUnique and prisma.reservation.* must resolve (requires Part 1 + db:generate)
# - Error class imports must resolve (requires Part 2)
# No endpoints yet — validation is that the server starts without errors
```

---

## Part 4 — Route `reservations.ts` + register in `index.ts`

### To-do
- [ ] Create `src/routes/reservations.ts` with 3 endpoints
- [ ] Register the router in `src/index.ts`

### 4.1 — Create `src/routes/reservations.ts`

```typescript
import { Router } from 'express'
import { reservationService } from '../services/reservationService.js'

const router = Router()

// POST /reservations — create reservation, initial status: HOLD
router.post('/', async (req, res) => {
  const reservation = await reservationService.createReservation(req.body)
  res.status(201).json(reservation)
})

// PATCH /reservations/:id/confirm — HOLD → CONFIRMED
router.patch('/:id/confirm', async (req, res) => {
  const reservation = await reservationService.confirmReservation(req.params.id)
  res.json(reservation)
})

// PATCH /reservations/:id/cancel — HOLD | CONFIRMED → CANCELLED
router.patch('/:id/cancel', async (req, res) => {
  const reservation = await reservationService.cancelReservation(req.params.id)
  res.json(reservation)
})

export default router
```

> **Critical convention:** No `try/catch`, no business logic, no validation in routes. Express 5 propagates async errors to `errorHandler` automatically.

### 4.2 — Update `src/index.ts`

Add the import and `app.use` alongside the existing routes:

```typescript
// Add with the other route imports:
import reservationsRouter from './routes/reservations.js'

// Add after app.use('/records', recordsRouter):
app.use('/reservations', reservationsRouter)
```

### Validation — Part 4 — full smoke tests

First, seed a room (see Part 5 below, or run the SQL directly):

```sql
INSERT INTO rooms (id, name, created_at)
VALUES ('11111111-1111-1111-1111-111111111111', 'Room Alpha', NOW());
```

Then run these requests in order:

```bash
ROOM_ID="11111111-1111-1111-1111-111111111111"
USER_ID="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

# 1. Create reservation → 201, status: HOLD
curl -s -X POST http://localhost:3000/reservations \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"2026-06-01T10:00:00Z\",\"endTime\":\"2026-06-01T11:00:00Z\"}" \
  | jq .
RESERVATION_ID="<id from response>"

# 2. Same overlapping slot → 409 SLOT_CONFLICT
curl -s -X POST http://localhost:3000/reservations \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"2026-06-01T10:30:00Z\",\"endTime\":\"2026-06-01T11:30:00Z\"}" \
  | jq .
# { "error": { "code": "SLOT_CONFLICT", "message": "..." } }

# 3. Non-existent room → 404 ROOM_NOT_FOUND
curl -s -X POST http://localhost:3000/reservations \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"00000000-0000-0000-0000-000000000000\",\"userId\":\"$USER_ID\",\"startTime\":\"2026-06-01T10:00:00Z\",\"endTime\":\"2026-06-01T11:00:00Z\"}" \
  | jq .

# 4. endTime <= startTime → 422 VALIDATION_ERROR
curl -s -X POST http://localhost:3000/reservations \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"2026-06-01T11:00:00Z\",\"endTime\":\"2026-06-01T10:00:00Z\"}" \
  | jq .

# 5. Confirm the reservation → 200, status: CONFIRMED
curl -s -X PATCH http://localhost:3000/reservations/$RESERVATION_ID/confirm | jq .

# 6. Confirm again → 409 INVALID_TRANSITION
curl -s -X PATCH http://localhost:3000/reservations/$RESERVATION_ID/confirm | jq .

# 7. Cancel → 200, status: CANCELLED
curl -s -X PATCH http://localhost:3000/reservations/$RESERVATION_ID/cancel | jq .

# 8. Cancel again → 409 INVALID_TRANSITION
curl -s -X PATCH http://localhost:3000/reservations/$RESERVATION_ID/cancel | jq .
```

---

## Part 5 — Dev seed

### To-do
- [ ] Create `prisma/seed.ts` with a test room
- [ ] Add `db:seed` script to `package.json`

### 5.1 — Create `prisma/seed.ts`

```typescript
import { PrismaClient } from '@prisma/client'

const prisma = new PrismaClient()

async function main() {
  const room = await prisma.room.upsert({
    where: { id: '11111111-1111-1111-1111-111111111111' },
    update: {},
    create: {
      id: '11111111-1111-1111-1111-111111111111',
      name: 'Room Alpha',
    },
  })
  console.log('Seeded room:', room.id, room.name)
}

main()
  .catch(console.error)
  .finally(() => prisma.$disconnect())
```

### 5.2 — Add script to `package.json`

```json
"db:seed": "tsx prisma/seed.ts"
```

### Validation — Part 5

```bash
npm run db:seed
# Output: Seeded room: 11111111-1111-1111-1111-111111111111 Room Alpha

# Idempotent — running again must not fail
npm run db:seed
```

---

## Final implementation checklist

### Part 1 — Schema and migration
- [ ] `prisma/schema.prisma` has `ReservationStatus` enum, `Room` model, `Reservation` model
- [ ] Every `Reservation` field uses `@map` to bridge `snake_case` DB ↔ `camelCase` Prisma
- [ ] Migration SQL has `CREATE EXTENSION IF NOT EXISTS btree_gist`
- [ ] Migration SQL has the exclusion constraint with `WHERE (status IN ('HOLD', 'CONFIRMED'))`
- [ ] `npm run db:generate` runs without errors

### Part 2 — Error classes
- [ ] `errors.ts` exports `AppError`, `ConflictError`, `NotFoundError`, `ValidationError`
- [ ] `errorHandler.ts` emits `{ error: { code, message } }` for `AppError`
- [ ] `errorHandler.ts` emits `{ error: { code: 'VALIDATION_ERROR', message } }` for `ZodError`
- [ ] `errorHandler.ts` emits `{ error: { code: 'INTERNAL_ERROR', message } }` for unhandled errors

### Part 3 — Service
- [ ] `CreateReservationSchema` validates `endTime > startTime` via `.refine()`
- [ ] `createReservation`: room existence check runs before `$transaction`
- [ ] `createReservation`: expiry sweep and insert are inside the same `$transaction`
- [ ] `createReservation`: exclusion constraint error → `ConflictError('SLOT_CONFLICT')`
- [ ] `confirmReservation`: expired hold → update to `EXPIRED` → throw `HOLD_EXPIRED`
- [ ] `confirmReservation`: status not `HOLD` → throw `INVALID_TRANSITION`
- [ ] `cancelReservation`: already `CANCELLED`/`EXPIRED` → throw `INVALID_TRANSITION`
- [ ] No function receives `req` or `res` — the service has no knowledge of HTTP

### Part 4 — Routes
- [ ] `reservations.ts` has no `try/catch` in any handler
- [ ] `reservations.ts` has no business logic — only `await service.method(...)` and `res.json(...)`
- [ ] `POST /reservations` returns 201
- [ ] `PATCH /reservations/:id/confirm` and `/cancel` return 200
- [ ] Router registered in `src/index.ts` under `/reservations`

### Part 5 — Seed
- [ ] `prisma/seed.ts` uses `upsert` — idempotent, safe to re-run
- [ ] `db:seed` script in `package.json`

---

## Execution order

```
Part 1 (schema + migration)
  ↓
Part 2 (error classes) ──┐
                         ├── can be done in parallel
Part 5 (seed)         ───┘
  ↓
Part 3 (service) — requires Parts 1 and 2
  ↓
Part 4 (routes + register) — requires Part 3
  ↓
Part 4 smoke tests
```
