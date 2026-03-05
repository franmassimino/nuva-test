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
