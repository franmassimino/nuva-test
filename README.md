# test-nuva

REST API for room reservation management built with Node.js, TypeScript, Express, and PostgreSQL.

## Stack

- **Runtime:** Node.js + TypeScript
- **Framework:** Express 5
- **ORM:** Prisma 6
- **Database:** PostgreSQL (via Docker)
- **Validation:** Zod

## Requirements

- Node.js 18+
- Docker and Docker Compose

## Setup

1. Copy the example env file and fill in the values:

```bash
cp .env.example .env
```

The `.env` file needs:

```
DATABASE_URL=postgresql://dev:dev@localhost:5433/interview
PORT=3000
NODE_ENV=development
```

2. Start the database:

```bash
docker-compose up -d
```

3. Install dependencies and run migrations:

```bash
npm install
npm run db:generate
npm run db:migrate
```

4. (Optional) Seed the database:

```bash
npm run db:seed
```

5. Start the dev server:

```bash
npm run dev
```

The server will be available at `http://localhost:3000`.

## API

| Method | Path                        | Description                          |
|--------|-----------------------------|--------------------------------------|
| GET    | /                           | Health check                         |
| POST   | /reservations               | Create a reservation (status: HOLD)  |
| PATCH  | /reservations/:id/confirm   | Confirm a reservation                |
| PATCH  | /reservations/:id/cancel    | Cancel a reservation                 |

### POST /reservations

Request body:

```json
{
  "roomId": "uuid",
  "userId": "uuid",
  "startTime": "2026-03-10T10:00:00Z",
  "endTime": "2026-03-10T11:00:00Z"
}
```

Reservations are created in `HOLD` status and transition to `CONFIRMED` or `CANCELLED` via the patch endpoints.

## Project structure

```
src/
  index.ts              # App entry point
  env.ts                # Env var validation (fails fast if misconfigured)
  routes/               # Route handlers — validate input, call service, return response
  services/             # Business logic and DB queries
  schemas/              # Zod schemas
  middleware/           # Error handler
  db/prisma.ts          # Prisma singleton client
prisma/
  schema.prisma         # DB schema
  migrations/           # Migration history
```

## Scripts

| Command              | Description                        |
|----------------------|------------------------------------|
| `npm run dev`        | Start dev server with hot reload   |
| `npm run build`      | Compile TypeScript                 |
| `npm run start`      | Run compiled output                |
| `npm run db:migrate` | Run pending migrations             |
| `npm run db:studio`  | Open Prisma Studio                 |
| `npm run db:reset`   | Reset DB and re-run all migrations |
| `npm run db:seed`    | Seed the database                  |
