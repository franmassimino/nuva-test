# Project Context

Express + TypeScript REST API with PostgreSQL via Prisma. Clean boilerplate for rapid feature development.

## Stack

- **Runtime:** Node.js, TypeScript
- **Framework:** Express 
- **ORM:** Prisma with PostgreSQL
- **Validation:** Zod
- **Dev runner:** tsx (no build step in dev)

## Running the project

```bash
docker-compose up -d   # start Postgres
npm install
npm run db:generate    # generate Prisma client
npm run db:migrate     # run migrations
npm run dev            # start dev server with hot reload
```

## Project structure

```
src/
  index.ts          # App entry — registers routes and middleware
  env.ts            # Env var validation with Zod — fails fast if misconfigured
  routes/           # Thin route handlers, no business logic
  services/         # Business logic and DB queries via Prisma
  middleware/       # Express middleware (error handler, etc.)
  db/prisma.ts      # Prisma singleton client
  types/index.ts    # Shared TypeScript types
prisma/
  schema.prisma     # DB schema — edit here, then run db:migrate
```

## Conventions

- **Routes are thin**: validate input with Zod, call a service, return response. No logic here.
- **Services own the logic**: all DB access and business rules live in services.
- **Validation at the boundary**: Zod schemas are defined next to the service they belong to.
- **No try/catch in routes**: Express 5 propagates async errors automatically to `errorHandler`.
- **snake_case in DB, camelCase in code**: use `@map` in Prisma schema to bridge the two.
- **Explicit over implicit**: prefer clear, readable code over clever abstractions.

## Adding a new resource

1. Add model to `prisma/schema.prisma`
2. `npm run db:migrate`
3. Create `src/services/xService.ts` — Zod schema + Prisma queries
4. Create `src/routes/x.ts` — route handlers calling the service
5. Register router in `src/index.ts`

## Current endpoints

| Method | Path        | Description          |
|--------|-------------|----------------------|
| GET    | /health     | DB connectivity check |
| GET    | /records    | List all records     |
| GET    | /records/:id | Get record by ID    |
| POST   | /records    | Create a record      |

## AI coding guidelines

- **Always read before editing**: understand existing code before suggesting changes.
- **Minimal diffs**: only change what's needed. Don't refactor things that aren't broken.
- **No placeholder code**: don't generate TODOs, stubs, or half-finished implementations.
- **Prefer real types**: avoid `any`. Use Zod inference or Prisma-generated types.
- **One concern per file**: routes handle HTTP, services handle logic, don't mix them.
- **Ask before adding dependencies**: new packages need a reason. Prefer what's already installed.
- **Migrations are destructive**: never edit an existing migration file. Always create a new one.
- **Environment variables**: never hardcode secrets. Always read from `process.env`.
