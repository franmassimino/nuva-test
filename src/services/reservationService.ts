import { Prisma } from '@prisma/client'
import { prisma } from '../db/prisma.js'
import { ConflictError, NotFoundError } from '../errors.js'
import { CreateReservationInput } from '../schemas/reservation.js'

const HOLD_DURATION_MS = 15 * 60 * 1_000

function isSlotConflict(err: unknown): boolean {
  return (
    (err instanceof Prisma.PrismaClientKnownRequestError ||
      err instanceof Prisma.PrismaClientUnknownRequestError) &&
    err.message.includes('reservations_no_overlap')
  )
}

async function expireStaleHolds(tx: Prisma.TransactionClient, roomId: string): Promise<void> {
  await tx.reservation.updateMany({
    where: {
      roomId,
      status: 'HOLD',
      holdExpiresAt: { lt: new Date() },
    },
    data: { status: 'EXPIRED' },
  })
}

export const reservationService = {
  async createReservation(input: CreateReservationInput) {
    const startTime = new Date(input.startTime)
    const endTime = new Date(input.endTime)

    const room = await prisma.room.findUnique({ where: { id: input.roomId } })
    if (!room) {
      throw new NotFoundError('ROOM_NOT_FOUND', 'Room not found')
    }

    try {
      return await prisma.$transaction(async (tx) => {
        await expireStaleHolds(tx, input.roomId)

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
      if (isSlotConflict(err)) {
        throw new ConflictError('SLOT_CONFLICT', 'The room is already booked for the requested time range')
      }
      throw err
    }
  },

  async confirmReservation(id: string) {
    const reservation = await prisma.reservation.findUnique({ where: { id } })
    if (!reservation) {
      throw new NotFoundError('RESERVATION_NOT_FOUND', 'Reservation not found')
    }

    if (reservation.status !== 'HOLD') {
      throw new ConflictError('INVALID_TRANSITION', `Cannot confirm a reservation with status ${reservation.status}`)
    }

    if (reservation.holdExpiresAt < new Date()) {
      await prisma.reservation.update({ where: { id }, data: { status: 'EXPIRED' } })
      throw new ConflictError('HOLD_EXPIRED', 'The hold has expired and can no longer be confirmed')
    }

    return prisma.reservation.update({ where: { id }, data: { status: 'CONFIRMED' } })
  },

  async cancelReservation(id: string) {
    const reservation = await prisma.reservation.findUnique({ where: { id } })
    if (!reservation) {
      throw new NotFoundError('RESERVATION_NOT_FOUND', 'Reservation not found')
    }

    if (reservation.status === 'CANCELLED' || reservation.status === 'EXPIRED') {
      throw new ConflictError('INVALID_TRANSITION', `Cannot cancel a reservation with status ${reservation.status}`)
    }

    return prisma.reservation.update({ where: { id }, data: { status: 'CANCELLED' } })
  },
}
