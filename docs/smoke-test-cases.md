# Smoke Test Cases — Reservation System

Run with: `bash smoke-test.sh` (server must be running with `npm run dev`)

---

## Happy path

### 1. Create reservation

**Request**
```
POST /reservations
```
```json
{
  "roomId": "11111111-1111-1111-1111-111111111111",
  "userId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  "startTime": "2026-06-01T10:00:00Z",
  "endTime": "2026-06-01T11:00:00Z"
}
```

**Expected: 201**
```json
{
  "id": "<uuid>",
  "roomId": "11111111-1111-1111-1111-111111111111",
  "userId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  "startTime": "2026-06-01T10:00:00.000Z",
  "endTime": "2026-06-01T11:00:00.000Z",
  "status": "HOLD",
  "holdExpiresAt": "<15 minutes from now>",
  "createdAt": "<now>"
}
```

---

### 5. Confirm reservation

**Request**
```
PATCH /reservations/:id/confirm
```

**Expected: 200**
```json
{
  "id": "<uuid>",
  "status": "CONFIRMED",
  ...
}
```

---

### 7. Cancel reservation

**Request**
```
PATCH /reservations/:id/cancel
```

**Expected: 200**
```json
{
  "id": "<uuid>",
  "status": "CANCELLED",
  ...
}
```

---

## Conflict cases

### 2. Overlapping slot

A reservation already exists for `10:00–11:00`. A new request for `10:30–11:30` overlaps.

**Request**
```
POST /reservations
```
```json
{
  "roomId": "11111111-1111-1111-1111-111111111111",
  "userId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  "startTime": "2026-06-01T10:30:00Z",
  "endTime": "2026-06-01T11:30:00Z"
}
```

**Expected: 409**
```json
{
  "error": {
    "code": "SLOT_CONFLICT",
    "message": "The room is already booked for the requested time range"
  }
}
```

> Enforced by the PostgreSQL exclusion constraint `reservations_no_overlap` — not application code.

---

### 6. Confirm an already-confirmed reservation

The reservation from case 1 was confirmed in case 5. Confirming it again hits an invalid state transition.

**Request**
```
PATCH /reservations/:id/confirm
```

**Expected: 409**
```json
{
  "error": {
    "code": "INVALID_TRANSITION",
    "message": "Cannot confirm a reservation with status CONFIRMED"
  }
}
```

---

### 8. Cancel an already-cancelled reservation

The reservation was cancelled in case 7.

**Request**
```
PATCH /reservations/:id/cancel
```

**Expected: 409**
```json
{
  "error": {
    "code": "INVALID_TRANSITION",
    "message": "Cannot cancel a reservation with status CANCELLED"
  }
}
```

---

## Not found cases

### 3. Non-existent room

**Request**
```
POST /reservations
```
```json
{
  "roomId": "00000000-0000-0000-0000-000000000000",
  "userId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  "startTime": "2026-06-01T10:00:00Z",
  "endTime": "2026-06-01T11:00:00Z"
}
```

**Expected: 404**
```json
{
  "error": {
    "code": "ROOM_NOT_FOUND",
    "message": "Room not found"
  }
}
```

---

### 9. Non-existent reservation

**Request**
```
PATCH /reservations/00000000-0000-0000-0000-000000000000/confirm
```

**Expected: 404**
```json
{
  "error": {
    "code": "RESERVATION_NOT_FOUND",
    "message": "Reservation not found"
  }
}
```

---

## Validation cases

### 4. endTime before startTime

**Request**
```
POST /reservations
```
```json
{
  "roomId": "11111111-1111-1111-1111-111111111111",
  "userId": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa",
  "startTime": "2026-06-01T11:00:00Z",
  "endTime": "2026-06-01T10:00:00Z"
}
```

**Expected: 422**
```json
{
  "error": {
    "code": "VALIDATION_ERROR",
    "message": "endTime: endTime must be after startTime"
  }
}
```

---

## State machine reference

```
                ┌─────────┐
                │  HOLD   │──── expires after 15 min ────► EXPIRED
                └─────────┘
                 │       │
            confirm     cancel
                 │       │
                 ▼       ▼
           CONFIRMED  CANCELLED
                 │
               cancel
                 │
                 ▼
            CANCELLED
```

| From | Action | To | Error if invalid |
|---|---|---|---|
| `HOLD` | confirm (within 15 min) | `CONFIRMED` | — |
| `HOLD` | confirm (expired) | `EXPIRED` | `HOLD_EXPIRED` |
| `HOLD` | cancel | `CANCELLED` | — |
| `CONFIRMED` | cancel | `CANCELLED` | — |
| `CONFIRMED` | confirm | — | `INVALID_TRANSITION` |
| `CANCELLED` | confirm or cancel | — | `INVALID_TRANSITION` |
| `EXPIRED` | confirm or cancel | — | `INVALID_TRANSITION` |
