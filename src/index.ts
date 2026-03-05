import './env.js'
import express from 'express'
import morgan from 'morgan'
import { env } from './env.js'
import reservationsRouter from './routes/reservations.js'
import { errorHandler } from './middleware/errorHandler.js'

const app = express()

app.use(morgan(env.NODE_ENV === 'production' ? 'combined' : 'dev'))
app.use(express.json())

app.get('/', (_req, res) => {
  res.json({ name: 'test-nuva', version: '1.0.0', status: 'ok' })
})

app.use('/reservations', reservationsRouter)

app.use(errorHandler)

app.listen(env.PORT, () => {
  console.log(`Server running at http://localhost:${env.PORT}`)
})
