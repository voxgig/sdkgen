import { survey } from './textguard'


process.once('message', async (job: { ids: string[], full: boolean }) => {
  try {
    process.send!({ ok: true, survey: await survey(job.ids, job.full) })
  }
  catch (err: any) {
    process.send!({ ok: false, error: String(err?.stack ?? err) })
  }
})

process.on('disconnect', () => process.exit(1))
