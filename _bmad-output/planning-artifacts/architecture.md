---
stepsCompleted: [1, 2, 3, 4, 5, 6, 7, 8]
lastStep: 8
status: 'complete'
completedAt: '2026-03-04'
inputDocuments:
  - docs/test.md
  - docs/repaso/concurrency.md
  - docs/repaso/database.md
workflowType: 'architecture'
project_name: 'test-nuva'
user_name: 'Francisco'
date: '2026-03-04'
---

# Architecture Decision Document

_This document builds collaboratively through step-by-step discovery. Sections are appended as we work through each architectural decision together._

## Project Context Analysis

### Requirements Overview

**Functional Requirements:**

- Una sala de reuniones puede tener múltiples reservas (en distintos slots)
- No pueden coexistir 2 reservas en el mismo slot de tiempo para la misma sala — el sistema debe garantizarlo
- Una reserva sigue una máquina de estados: `HOLD → CONFIRMED | CANCELLED | EXPIRED`
- Un HOLD dura exactamente 15 minutos; al vencerse, la reserva pasa a EXPIRED/CANCELLED automáticamente
- Foco inicial: un único endpoint de reserva (POST)

**Non-Functional Requirements:**

- **Consistencia fuerte** — el double-booking es un error de negocio crítico; debe prevenirse a nivel de base de datos, no solo en código
- **Gestión de TTL** — el expiry de HOLD debe ser confiable; no puede depender únicamente de que el cliente haga una acción
- **Concurrencia** — múltiples requests simultáneos al mismo slot deben resolverse correctamente sin race conditions

**Scale & Complexity:**

- Primary domain: API backend (REST)
- Complexity level: **media** — dominio pequeño, pero núcleo técnico no trivial (concurrencia + state machine con TTL)
- Estimated architectural components: route, service, Prisma schema con constraint, mecanismo de expiración

### Technical Constraints & Dependencies

- Stack fijo: **Express + TypeScript + PostgreSQL + Prisma + tsx**
- Sin frontend, sin auth por ahora
- Sin epics/UX spec formales — los requisitos provienen de descripción directa

### Cross-Cutting Concerns Identified

1. **Concurrencia** — prevención de double-booking en el mismo slot (problema central)
2. **State machine** — transiciones válidas de estado de la reserva y sus reglas de negocio
3. **Expiry automático de HOLD** — cómo se dispara la cancelación a los 15 min (scheduled job vs. lazy evaluation)
4. **Error handling** — slot ocupado, HOLD expirado, transición de estado inválida

## Starter Template Evaluation

### Primary Technology Domain

API backend REST — confirmado por proyecto existente y requisitos.

### Starter Options Considered

El proyecto ya cuenta con un boilerplate propio (Express + TypeScript + Prisma). No se evalúan starters externos — las decisiones de fundación están tomadas.

### Selected Starter: Proyecto existente (test-nuva boilerplate)

**Rationale:** El stack está establecido, el proyecto arranca, y el patrón routes/services/middleware ya está definido. Construir sobre esto es la decisión correcta.

**Architectural Decisions Provided by the Existing Base:**

- **Language & Runtime:** TypeScript + Node.js, tsx en dev (sin transpilación manual)
- **Framework:** Express 5 — async errors propagados automáticamente al errorHandler
- **ORM:** Prisma con PostgreSQL — migraciones, tipo-seguro, `$transaction` disponible
- **Validación:** Zod — schemas junto al servicio que los usa
- **Estructura:** routes (thin) → services (lógica + DB) → middleware (error handler)
- **Convenciones:** snake_case en DB, camelCase en código, `@map` en Prisma schema

## Core Architectural Decisions

### Decision Priority Analysis

**Critical Decisions (Block Implementation):**
- Modelado de reserva con `start_time + end_time`
- Prevención de double-booking con exclusion constraint condicional
- Mecanismo de expiry del HOLD por lazy evaluation

**Important Decisions (Shape Architecture):**
- Contrato del endpoint POST /reservations

**Deferred Decisions (Post-MVP):**
- Autenticación y autorización
- Infraestructura y deployment
- Rate limiting
- Monitoring y logging

### Data Architecture

**Modelado del slot:**
- Decisión: `start_time + end_time` (timestamps) — duración variable, soporte para múltiples slots consecutivos
- Rationale: Una reunión puede durar lo que sea (30 min, 1 hora, etc.); el rango de tiempo es el concepto correcto

**Prevención de double-booking:**
- Decisión: PostgreSQL Exclusion Constraint condicional
- Constraint: `EXCLUDE USING gist (room_id WITH =, tsrange(start_time, end_time) WITH &&) WHERE (status IN ('HOLD', 'CONFIRMED'))`
- Requiere extensión `btree_gist` habilitada en PostgreSQL
- El constraint es condicional — reservas CANCELLED/EXPIRED no bloquean el slot
- Prisma no soporta este constraint nativamente → se crea via `$executeRaw` en migración

**Expiry automático del HOLD:**
- Decisión: Lazy evaluation
- Mecanismo: Al inicio de cada request de reserva, el service expira primero todos los HOLDs vencidos (`hold_expires_at < NOW()`) de la sala solicitada, actualizando su status a `EXPIRED`, dentro de la misma transacción
- Sin jobs externos, sin dependencias adicionales
- El campo `hold_expires_at = created_at + 15 minutos` se calcula al crear la reserva

### API & Communication Patterns

**Endpoint:** `POST /reservations`

**Request body:**
```json
{
  "room_id": "string",
  "user_id": "string",
  "start_time": "ISO8601 datetime",
  "end_time": "ISO8601 datetime"
}
```

**Response 201 — reserva creada en HOLD:**
```json
{
  "id": "string",
  "room_id": "string",
  "user_id": "string",
  "start_time": "ISO8601 datetime",
  "end_time": "ISO8601 datetime",
  "status": "HOLD",
  "hold_expires_at": "ISO8601 datetime",
  "created_at": "ISO8601 datetime"
}
```

**Errores:**
- `409 Conflict` — slot ocupado (exclusion constraint violation)
- `422 Unprocessable Entity` — validación fallida (end_time <= start_time, campos faltantes)

### Decision Impact Analysis

**Implementation Sequence:**
1. Habilitar extensión `btree_gist` en migración
2. Definir schema Prisma con modelo `Reservation` y campo `status`
3. Crear exclusion constraint condicional via `$executeRaw`
4. Implementar `reservationService` con lógica de lazy expiry + inserción en `$transaction`
5. Implementar route `POST /reservations`

**Cross-Component Dependencies:**
- El constraint vive en la DB — cualquier error de constraint debe capturarse en el service y traducirse a 409
- La lazy expiry debe ocurrir dentro de la misma transacción que la inserción, para evitar race conditions entre el expiry y la nueva reserva

## Implementation Patterns & Consistency Rules

### Naming Patterns

**Database:** `snake_case`, tablas en plural
- `reservations`, `rooms`
- Columnas: `room_id`, `start_time`, `end_time`, `hold_expires_at`, `created_at`

**Código TypeScript:** `camelCase`
- Servicios: `reservationService.ts`
- Funciones: `createReservation`, `expireHoldReservations`
- Variables: `roomId`, `startTime`, `holdExpiresAt`

**API endpoints:** plural, kebab-case
- `POST /reservations`

**JSON fields en responses:** `camelCase`
- `roomId`, `startTime`, `endTime`, `holdExpiresAt`, `createdAt`

### Format Patterns

**Response de éxito — directa, sin wrapper:**
```json
{
  "id": "uuid",
  "roomId": "uuid",
  "userId": "uuid",
  "startTime": "2026-03-04T10:00:00Z",
  "endTime": "2026-03-04T11:00:00Z",
  "status": "HOLD",
  "holdExpiresAt": "2026-03-04T10:15:00Z",
  "createdAt": "2026-03-04T09:59:00Z"
}
```

**Response de error — estructurada con `code` + `message`:**
```json
{
  "error": {
    "code": "SLOT_CONFLICT",
    "message": "The room is already booked for the requested time range"
  }
}
```

**Códigos de error definidos:**

| code | HTTP status | Cuándo |
|---|---|---|
| `SLOT_CONFLICT` | 409 | Exclusion constraint violation — slot ocupado |
| `VALIDATION_ERROR` | 422 | Zod schema falla — campos inválidos o faltantes |
| `ROOM_NOT_FOUND` | 404 | `room_id` no existe en la DB |
| `INTERNAL_ERROR` | 500 | Error inesperado no manejado |

**Fechas:** siempre ISO 8601 UTC en JSON (`"2026-03-04T10:00:00Z"`)

### Process Patterns

**Error handling — errores tipados en el service, nunca en routes:**

```typescript
// El service lanza errores de dominio tipados
throw new ConflictError('SLOT_CONFLICT', 'The room is already booked for the requested time range')
throw new NotFoundError('ROOM_NOT_FOUND', 'Room not found')
throw new ValidationError('VALIDATION_ERROR', 'end_time must be after start_time')

// El errorHandler global los traduce a HTTP responses estructuradas
// Las routes NUNCA tienen try/catch
```

**Orden de operaciones en la transacción de reserva (siempre este orden):**
1. Validar input con Zod (antes de abrir transacción)
2. Verificar que `room_id` existe con `findUnique` → `throw new NotFoundError('ROOM_NOT_FOUND', ...)` si no existe
3. Abrir `$transaction`
4. Expirar HOLDs vencidos de la sala (`hold_expires_at < NOW() AND status = 'HOLD'`)
5. Intentar insertar nueva reserva
6. Si Prisma lanza error de constraint → capturar → `throw new ConflictError(...)`
7. Commit implícito de `$transaction`

**Validación:** siempre en el service con Zod, antes de tocar la DB. Las routes solo parsean el body y llaman al service.

### Enforcement — All Agents MUST

- Nunca poner lógica de negocio en routes — solo parsear input y llamar al service
- Nunca usar `try/catch` en routes — Express 5 propaga async errors automáticamente
- Siempre realizar el expiry dentro de la misma `$transaction` que la inserción
- Siempre traducir errores de Prisma a errores de dominio tipados en el service, nunca exponerlos directamente
- Siempre usar `camelCase` en JSON responses aunque la DB use `snake_case`
- Nunca exponer detalles internos de Prisma o PostgreSQL en las responses de error

### Anti-Patterns

- ❌ `res.status(409).json({ message: 'conflict' })` en la route
- ❌ Lógica de expiry fuera de la transacción de inserción
- ❌ Exponer `PrismaClientKnownRequestError` directamente al cliente
- ❌ JSON fields en `snake_case` (`hold_expires_at` en lugar de `holdExpiresAt`)

## Project Structure & Boundaries

### Complete Project Directory Structure

```
test-nuva/
├── package.json
├── tsconfig.json
├── .env
├── .env.example
├── .gitignore
├── docker-compose.yml
├── prisma/
│   ├── schema.prisma               # Modelos Reservation y Room
│   └── migrations/
│       └── <timestamp>_init/
│           └── migration.sql       # CREATE EXTENSION btree_gist + exclusion constraint
├── src/
│   ├── index.ts                    # Entry point — registra routes y middleware
│   ├── env.ts                      # Validación de env vars con Zod
│   ├── db/
│   │   └── prisma.ts               # Prisma singleton client
│   ├── routes/
│   │   ├── health.ts               # GET /health (existente)
│   │   ├── records.ts              # GET/POST /records (existente)
│   │   └── reservations.ts         # POST /reservations, PATCH /:id/confirm, PATCH /:id/cancel
│   ├── services/
│   │   ├── recordService.ts        # Existente
│   │   └── reservationService.ts   # createReservation, confirmReservation, cancelReservation
│   ├── middleware/
│   │   ├── errorHandler.ts         # Global Express error handler
│   │   └── errors.ts               # ConflictError, NotFoundError, ValidationError, HoldExpiredError
│   └── types/
│       └── index.ts                # Tipos TypeScript compartidos
└── docs/
    └── test.md                     # Requisitos del proyecto (doc de entrada)
```

### Architectural Boundaries

**API Boundaries:**

| Método | Path | Descripción |
|---|---|---|
| `POST` | `/reservations` | Crear reserva (estado inicial: HOLD) |
| `PATCH` | `/reservations/:id/confirm` | HOLD → CONFIRMED |
| `PATCH` | `/reservations/:id/cancel` | HOLD \| CONFIRMED → CANCELLED |

**Component Boundaries:**
- `routes/reservations.ts` — parsea body/params, llama al service, retorna response. Sin lógica.
- `services/reservationService.ts` — toda la lógica de negocio: validación Zod, lazy expiry, transacciones, traducción de errores de Prisma a errores de dominio
- `middleware/errors.ts` — clases de error tipadas: `ConflictError`, `HoldExpiredError`, `InvalidTransitionError`, `NotFoundError`, `ValidationError`
- `middleware/errorHandler.ts` — mapea errores de dominio a HTTP responses estructuradas

**Data Boundary:**
- Todo acceso a DB via Prisma singleton (`db/prisma.ts`)
- El exclusion constraint vive en la DB — no en código
- `$transaction` envuelve atómicamente: expiry sweep + insert (solo en POST)

### Requirements to Structure Mapping

**POST /reservations:**
- Route: `src/routes/reservations.ts`
- Service: `reservationService.createReservation()`
- Lógica: Zod validation → `$transaction` [expireHolds + insert] → catch constraint → `ConflictError`
- Migration: `btree_gist` extension + exclusion constraint condicional

**PATCH /reservations/:id/confirm:**
- Route: `src/routes/reservations.ts`
- Service: `reservationService.confirmReservation(id)`
- Lógica: fetch → check expiry → check status → update CONFIRMED
- Errores: `RESERVATION_NOT_FOUND`, `HOLD_EXPIRED`, `INVALID_TRANSITION`

**PATCH /reservations/:id/cancel:**
- Route: `src/routes/reservations.ts`
- Service: `reservationService.cancelReservation(id)`
- Lógica: fetch → check status (HOLD | CONFIRMED) → update CANCELLED
- Errores: `RESERVATION_NOT_FOUND`, `INVALID_TRANSITION`

### Data Flow

```
POST /reservations
  → routes/reservations.ts
  → reservationService.createReservation()
      → Zod validation
      → prisma.$transaction([
          expireHolds(roomId),      ← UPDATE EXPIRED where hold_expires_at < NOW()
          insert(reservation)        ← INSERT → exclusion constraint si hay conflicto
        ])
      → PrismaClientKnownRequestError → ConflictError (409 SLOT_CONFLICT)

PATCH /reservations/:id/confirm
  → routes/reservations.ts
  → reservationService.confirmReservation(id)
      → fetch reservation → 404 si no existe
      → hold_expires_at < NOW() → update EXPIRED → throw HoldExpiredError (409 HOLD_EXPIRED)
      → status !== HOLD → throw InvalidTransitionError (409 INVALID_TRANSITION)
      → update CONFIRMED → 200

PATCH /reservations/:id/cancel
  → routes/reservations.ts
  → reservationService.cancelReservation(id)
      → fetch reservation → 404 si no existe
      → status === CANCELLED | EXPIRED → throw InvalidTransitionError (409 INVALID_TRANSITION)
      → update CANCELLED → 200
```

### Error Code Reference

| code | HTTP | Cuándo |
|---|---|---|
| `SLOT_CONFLICT` | 409 | Exclusion constraint violation — slot ocupado |
| `HOLD_EXPIRED` | 409 | Se intenta confirmar un HOLD vencido |
| `INVALID_TRANSITION` | 409 | Transición de estado inválida |
| `RESERVATION_NOT_FOUND` | 404 | ID de reserva no existe |
| `ROOM_NOT_FOUND` | 404 | `room_id` no existe |
| `VALIDATION_ERROR` | 422 | Zod schema falla |
| `INTERNAL_ERROR` | 500 | Error inesperado |

## Architecture Validation Results

### Coherence Validation ✅

**Decision Compatibility:**
Todo el stack trabaja en conjunto sin conflictos. Express 5 + Prisma + PostgreSQL + Zod es una combinación probada y bien soportada. `btree_gist` es una extensión estándar de PostgreSQL. `tsx` no interfiere con nada en runtime.

**Pattern Consistency:**
Las convenciones son consistentes end-to-end: `snake_case` en DB → `@map` en Prisma → `camelCase` en código y JSON responses. El patrón de errores tipados es uniforme en los tres endpoints. Zod siempre en el service, nunca en la route.

**Structure Alignment:**
La estructura de archivos soporta exactamente las decisiones tomadas. Un solo `reservationService.ts` con tres funciones, un solo `reservations.ts` con tres routes. Sin sobreingeniería.

### Requirements Coverage Validation ✅

**Functional Requirements Coverage:**

| Requisito | Soporte arquitectónico |
|---|---|
| No double-booking | Exclusion constraint en DB (`btree_gist`) |
| HOLD → CONFIRMED / CANCELLED / EXPIRED | State machine en service con errores tipados |
| Expiry automático a los 15 min | Lazy evaluation en `$transaction` de POST |
| Concurrencia sin race conditions | Constraint a nivel DB + transacción atómica |
| Room validation | `findUnique` explícito antes de la transacción |

**Non-Functional Requirements Coverage:**

- **Consistencia fuerte:** ✅ DB-level exclusion constraint — el double-booking es imposible a nivel de storage
- **Gestión de TTL:** ✅ Lazy expiry dentro de la misma transacción que el insert — confiable sin jobs externos
- **Concurrencia:** ✅ PostgreSQL serializa conflictos automáticamente vía el exclusion constraint

### Implementation Readiness Validation ✅

**Decision Completeness:** Todas las decisiones críticas están documentadas con rationale. El orden de operaciones está especificado paso a paso para cada endpoint.

**Structure Completeness:** Árbol de proyecto completo, todos los archivos nombrados, boundaries definidos.

**Pattern Completeness:** Naming conventions, error codes, response shapes, proceso de transacción — todo especificado. No hay ambigüedad que pueda causar inconsistencia entre agentes.

### Gap Analysis Results

**Gap resuelto durante validación:**
- Room validation — se decidió verificar explícitamente con `findUnique` antes de la transacción (opción A: explicit over implicit), lanzando `ROOM_NOT_FOUND` 404. El orden de operaciones en Process Patterns fue actualizado.

**Sin gaps críticos ni importantes restantes.**

### Architecture Completeness Checklist

**✅ Requirements Analysis**
- [x] Contexto del proyecto analizado
- [x] Escala y complejidad evaluadas
- [x] Restricciones técnicas identificadas
- [x] Cross-cutting concerns mapeados

**✅ Architectural Decisions**
- [x] Decisiones críticas documentadas con rationale
- [x] Stack tecnológico completamente especificado
- [x] Patrones de integración definidos
- [x] Consideraciones de concurrencia resueltas a nivel DB

**✅ Implementation Patterns**
- [x] Convenciones de naming establecidas
- [x] Patrones de estructura definidos
- [x] Patrones de error handling especificados
- [x] Orden de operaciones documentado por endpoint

**✅ Project Structure**
- [x] Estructura de directorios completa
- [x] Boundaries de componentes establecidos
- [x] Requisitos mapeados a archivos específicos
- [x] Puntos de integración definidos

### Architecture Readiness Assessment

**Overall Status: READY FOR IMPLEMENTATION**

**Confidence Level: High**

**Key Strengths:**
- Consistencia garantizada a nivel DB — no depende de coordinación en código
- Lazy expiry sin dependencias externas — simple y confiable
- Patrón de errores tipados uniforme — fácil de mantener y extender
- Estructura minimal alineada exactamente con los requisitos actuales

**Areas for Future Enhancement:**
- Autenticación y autorización (post-MVP)
- Rate limiting por sala o usuario
- Monitoring y logging estructurado
- Endpoint GET para consultar reservas

### Implementation Handoff

**AI Agent Guidelines:**
- Seguir el orden de operaciones exacto documentado en Process Patterns para cada endpoint
- Nunca poner lógica de negocio en routes — solo parsear y llamar al service
- Usar `$transaction` para el flujo de POST — expiry + insert son atómicos
- Traducir todos los errores de Prisma a errores de dominio tipados antes de que lleguen al errorHandler
- Respetar camelCase en JSON responses aunque la DB use snake_case

**First Implementation Priority:**
1. Habilitar extensión `btree_gist` en migración inicial
2. Definir modelo `Reservation` en `prisma/schema.prisma`
3. Crear exclusion constraint condicional via `$executeRaw`
4. Implementar clases de error en `middleware/errors.ts`
5. Implementar `reservationService.ts`
6. Implementar routes en `reservations.ts`
7. Registrar router en `src/index.ts`
