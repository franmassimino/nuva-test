import { Router } from 'express'
import { reservationService } from '../services/reservationService.js'
import { CreateReservationSchema, ReservationParamsSchema } from '../schemas/reservation.js'

const router = Router()

router.post('/', async (req, res) => {
  const input = CreateReservationSchema.parse(req.body)
  const reservation = await reservationService.createReservation(input)
  res.status(201).json(reservation)
})

router.patch('/:id/confirm', async (req, res) => {
  const { id } = ReservationParamsSchema.parse(req.params)
  const reservation = await reservationService.confirmReservation(id)
  res.json(reservation)
})

router.patch('/:id/cancel', async (req, res) => {
  const { id } = ReservationParamsSchema.parse(req.params)
  const reservation = await reservationService.cancelReservation(id)
  res.json(reservation)
})

export default router
