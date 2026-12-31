import { newId } from './RecordStore.js';
// Records that end at a time of their own. `ended` hears of each that goes,
// whether it expired or was deleted.
export class ExpiringStore {
    ended;
    items = new Map();
    constructor(ended = () => { }) {
        this.ended = ended;
    }
    add(item) {
        const id = newId();
        this.items.set(id, item);
        return id;
    }
    get(id, now = Date.now()) {
        this.deleteWhere((item) => item.expires <= now);
        return this.items.get(id);
    }
    count(now = Date.now()) {
        this.deleteWhere((item) => item.expires <= now);
        return this.items.size;
    }
    delete(id) {
        const had = this.items.delete(id);
        if (had)
            this.ended(id);
        return had;
    }
    deleteWhere(test) {
        for (const [id, item] of this.items) {
            if (test(item))
                this.delete(id);
        }
    }
}
//# sourceMappingURL=ExpiringStore.js.map