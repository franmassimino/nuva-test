import { z } from 'zod'

export const ReservationParamsSchema = z.object({
  id: z.string().uuid(),
})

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
