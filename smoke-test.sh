#!/usr/bin/env bash
set -uo pipefail

BASE_URL="http://localhost:3000"
ROOM_ID="11111111-1111-1111-1111-111111111111"
USER_ID="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"

# Unique date per run so slots never collide with previous runs
RUN_DATE=$(date -u +"%Y-%m-%dT%H:%M:%SZ" --date="$(date) + $RANDOM seconds")
START=$(date -u +"%Y-%m-%dT%H:00:00Z" --date="2030-01-01 $((RANDOM % 8 + 8)):00")
END=$(date -u +"%Y-%m-%dT%H:00:00Z" --date="2030-01-01 $((RANDOM % 8 + 8 + 1)):00")
OVERLAP_START=$(date -u +"%Y-%m-%dT%H:30:00Z" --date="2030-01-01 $((RANDOM % 8 + 8)):00")
OVERLAP_END=$(date -u +"%Y-%m-%dT%H:30:00Z" --date="2030-01-01 $((RANDOM % 8 + 8 + 1)):00")

# Simpler: just hardcode far-future dates with a random minute offset for uniqueness
OFFSET=$((RANDOM % 10000))
START="2035-06-01T${OFFSET:0:2}:00:00Z"

# Actually simplest: use fixed unique slots per run using epoch
EPOCH=$(date +%s)
HOUR=$(( (EPOCH / 3600) % 24 ))
SLOT_DATE="2035-$(printf '%02d' $((EPOCH % 12 + 1)))-$(printf '%02d' $((EPOCH % 28 + 1)))"
START="${SLOT_DATE}T10:00:00Z"
END="${SLOT_DATE}T11:00:00Z"
OVERLAP_START="${SLOT_DATE}T10:30:00Z"
OVERLAP_END="${SLOT_DATE}T11:30:00Z"

GREEN='\033[0;32m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

pass() { echo -e "${GREEN}✓ $1${NC}"; }
fail() { echo -e "${RED}✗ $1${NC}"; }
section() { echo -e "\n${CYAN}--- $1 ---${NC}"; }

extract_id() {
  echo "$1" | grep -o '"id":"[^"]*"' | head -1 | sed 's/"id":"//;s/"//'
}

check() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  echo "  response: $actual"
  if echo "$actual" | grep -q "\"$expected\""; then
    pass "$label"
  else
    fail "$label (expected \"$expected\" in response)"
  fi
}

# ---------------------------------------------------------------------------

section "1. Create reservation → 201 HOLD"
RESPONSE=$(curl -s -o - -w "\n%{http_code}" -X POST "$BASE_URL/reservations" \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"$START\",\"endTime\":\"$END\"}")
HTTP_CODE=$(echo "$RESPONSE" | tail -1)
BODY=$(echo "$RESPONSE" | head -1)
RESERVATION_ID=$(extract_id "$BODY")
check "status HOLD" "HOLD" "$BODY"
[[ "$HTTP_CODE" == "201" ]] && pass "HTTP 201" || fail "HTTP $HTTP_CODE (expected 201)"
echo "  reservation id: $RESERVATION_ID"

# ---------------------------------------------------------------------------

section "2. Overlapping slot → 409 SLOT_CONFLICT"
RESPONSE=$(curl -s -X POST "$BASE_URL/reservations" \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"$OVERLAP_START\",\"endTime\":\"$OVERLAP_END\"}")
check "code SLOT_CONFLICT" "SLOT_CONFLICT" "$RESPONSE"

# ---------------------------------------------------------------------------

section "3. Non-existent room → 404 ROOM_NOT_FOUND"
RESPONSE=$(curl -s -X POST "$BASE_URL/reservations" \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"00000000-0000-0000-0000-000000000000\",\"userId\":\"$USER_ID\",\"startTime\":\"$START\",\"endTime\":\"$END\"}")
check "code ROOM_NOT_FOUND" "ROOM_NOT_FOUND" "$RESPONSE"

# ---------------------------------------------------------------------------

section "4. endTime <= startTime → 422 VALIDATION_ERROR"
RESPONSE=$(curl -s -X POST "$BASE_URL/reservations" \
  -H "Content-Type: application/json" \
  -d "{\"roomId\":\"$ROOM_ID\",\"userId\":\"$USER_ID\",\"startTime\":\"$END\",\"endTime\":\"$START\"}")
check "code VALIDATION_ERROR" "VALIDATION_ERROR" "$RESPONSE"

# ---------------------------------------------------------------------------

section "5. Confirm reservation → 200 CONFIRMED"
RESPONSE=$(curl -s -X PATCH "$BASE_URL/reservations/$RESERVATION_ID/confirm")
check "status CONFIRMED" "CONFIRMED" "$RESPONSE"

# ---------------------------------------------------------------------------

section "6. Confirm again → 409 INVALID_TRANSITION"
RESPONSE=$(curl -s -X PATCH "$BASE_URL/reservations/$RESERVATION_ID/confirm")
check "code INVALID_TRANSITION" "INVALID_TRANSITION" "$RESPONSE"

# ---------------------------------------------------------------------------

section "7. Cancel reservation → 200 CANCELLED"
RESPONSE=$(curl -s -X PATCH "$BASE_URL/reservations/$RESERVATION_ID/cancel")
check "status CANCELLED" "CANCELLED" "$RESPONSE"

# ---------------------------------------------------------------------------

section "8. Cancel again → 409 INVALID_TRANSITION"
RESPONSE=$(curl -s -X PATCH "$BASE_URL/reservations/$RESERVATION_ID/cancel")
check "code INVALID_TRANSITION" "INVALID_TRANSITION" "$RESPONSE"

# ---------------------------------------------------------------------------

section "9. Non-existent reservation → 404 RESERVATION_NOT_FOUND"
RESPONSE=$(curl -s -X PATCH "$BASE_URL/reservations/00000000-0000-0000-0000-000000000000/confirm")
check "code RESERVATION_NOT_FOUND" "RESERVATION_NOT_FOUND" "$RESPONSE"

echo ""
