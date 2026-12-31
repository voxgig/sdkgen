import { newId } from './RecordStore.js'

// Records that end at a time of their own. `ended` hears of each that goes,
// whether it expired or was deleted.
export class ExpiringStore<T extends { expires: number }> {
  private items = new Map<string, T>()

  constructor(private readonly ended: (id: string) => void = () => {}) {}

  add(item: T): string {
    const id = newId()
    this.items.set(id, item)
    return id
  }

  get(id: string, now = Date.now()): T | undefined {
    this.deleteWhere((item) => item.expires <= now)
    return this.items.get(id)
  }

  count(now = Date.now()): number {
    this.deleteWhere((item) => item.expires <= now)
    return this.items.size
  }

  delete(id: string): boolean {
    const had = this.items.delete(id)
    if (had) this.ended(id)
    return had
  }

  deleteWhere(test: (item: T) => boolean): void {
    for (const [id, item] of this.items) {
      if (test(item)) this.delete(id)
    }
  }
}
