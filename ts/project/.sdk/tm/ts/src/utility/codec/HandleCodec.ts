import { asSource } from '../BinaryUtility'
import { RAW_BODY } from '../MediaUtility'
import { isMap } from '../OptionUtility'


type BinaryLinkDef = { op: string, action: string }


// The action whose points move a slot's bytes ('' for the entity's own), the
// operations that read and write them, the most bytes that write takes, and,
// by direction, the operation that hands out a link to them. A read that is no
// load sends the entity's match as its data, less the names in `omit`.
type BinarySlotDef = {
  action: string
  read?: string
  write?: string
  omit?: string[]
  max?: number
  link?: { read?: BinaryLinkDef, write?: BinaryLinkDef }
}


// Where a slot's bytes move, as an answer states it. Those of a write go in
// a form where it has `file`: after its fields, as the part of that name.
type BinaryLinkInfo = {
  url: string
  method: string
  headers: Record<string, string>
  fields?: Record<string, any>
  file?: string
  expires?: string
}


type HandleControl = Record<string, any>

type HandleOptions = Record<string, any>


type HandleCall = {
  entity: any
  slot: string
  op: string
  select: Record<string, any>
  direction: 'read' | 'write'
  // Set where a link moves the bytes: the call that would move them directly.
  filed?: { op: string, action: string }
}


// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's.
class BinaryHandle<E = any> {
  #entity: any
  #slot: string
  #def?: BinarySlotDef

  constructor(entity: E, slots: Record<string, BinarySlotDef>, slot?: string) {
    this.#entity = entity
    this.#slot = null == slot ? '' : String(slot)
    this.#def = Object.prototype.hasOwnProperty.call(slots, this.#slot) ?
      slots[this.#slot] : undefined
  }

  get name(): string {
    return this.#slot
  }

  // The whole body, or one range of it, within maxBuffer.
  async bytes(opts?: HandleOptions, ctrl?: HandleControl): Promise<Uint8Array> {
    const call = this.#call('read', opts)
    const feature = this.#feature()
    if (null != feature) {
      return feature.bytes(call, opts, ctrl)
    }
    if (null != opts?.range) {
      throw this.#inactive('a range')
    }
    const transfer: Record<string, any> = { slot: this.#slot, direction: 'read' }
    await this.#entity[call.op](call.select, { ...(ctrl || {}), transfer })
    return transfer.bytes ?? new Uint8Array(0)
  }

  // Sends a source as the slot's body; resolves to the entity.
  async put(source: any, opts?: HandleOptions, ctrl?: HandleControl): Promise<E> {
    const call = this.#call('write', opts, source)
    const feature = this.#feature()
    if (null != feature) {
      return feature.put(call, source, opts, ctrl)
    }
    const transfer = { slot: this.#slot, direction: 'write' }
    await this.#entity[call.op]({ ...call.select, [RAW_BODY]: source },
      { ...(ctrl || {}), transfer })
    return this.#entity
  }

  // Where the slot's bytes move, for a caller that moves them itself: a
  // capability, so a secret. The entity's record is left as it is.
  async link(way: 'read' | 'write', opts?: HandleOptions, ctrl?: HandleControl):
    Promise<BinaryLinkInfo> {
    const call = this.#linked(way)
    return this.#feature().link(call, opts, ctrl)
  }

  // The body as it arrives, at constant memory.
  async stream(opts?: HandleOptions, ctrl?: HandleControl): Promise<any> {
    return this.#feature('stream').stream(this.#call('read', opts), opts, ctrl)
  }

  async open(opts?: HandleOptions, ctrl?: HandleControl): Promise<any> {
    return this.#feature('open').stream(this.#call('read', opts), opts, ctrl)
  }

  // The body copied into a WritableStream or a callback; resolves to the entity.
  async pipe(sink: any, opts?: HandleOptions, ctrl?: HandleControl): Promise<E> {
    return this.#feature('pipe').pipe(this.#call('read', opts), sink, opts, ctrl)
  }

  // The body written to the caller's path; resolves to the entity.
  async save(path: string, opts?: HandleOptions, ctrl?: HandleControl): Promise<E> {
    return this.#feature('save').save(this.#call('read', opts), path, opts, ctrl)
  }

  // Under the server's name, once made safe; resolves to the entity.
  async saveInto(dir: string, opts?: HandleOptions, ctrl?: HandleControl): Promise<E> {
    return this.#feature('saveInto').saveInto(this.#call('read', opts), dir, opts, ctrl)
  }

  // What the server said of the last completed transfer of this slot.
  info(): Record<string, any> | undefined {
    this.#known()
    return this.#entity._client?._binary?.info(this.#entity, this.#slot)
  }

  // The resume token of this slot's last download kept partial, if any.
  token(): Record<string, any> | undefined {
    this.#known()
    return this.#entity._client?._binary?.token?.(this.#entity, this.#slot)
  }

  #feature(what?: string): any {
    const feature = this.#entity._client?._binary
    if (null == feature && null != what) {
      const def = this.#def
      throw null != def && null == def.read && null != def.link?.read ?
        this.#unlinked('read') : this.#inactive(what)
    }
    return feature
  }

  #call(way: 'read' | 'write', opts?: HandleOptions, source?: any): HandleCall {
    const def = this.#known()
    if (null != def.link?.[way] && (null == def[way] || this.#over(def, source))) {
      return this.#linked(way)
    }
    const op = this.#direction(way)[way] as string
    if ('write' === way || 'load' === op) {
      return this.#of(way, op, def.action)
    }
    this.#whole(op, opts)
    return this.#of(way, op, def.action, this.#data(op, def.omit, opts?.args))
  }

  // More than the direct write takes, which goes by the link where this SDK can.
  #over(def: BinarySlotDef, source: any): boolean {
    return null != def.max && def.max < (asSource(source)?.size ?? 0) && this.#links()
  }

  #links(): boolean {
    return 'function' === typeof this.#feature()?.source?.('link')
  }

  // The call that gets the slot's link, filed as the one it stands for.
  #linked(way: 'read' | 'write'): HandleCall {
    const def = this.#known()
    const link = def.link?.[way]
    if (null == link) {
      throw this.#refused(way, ' by a link.')
    }
    if (!this.#links()) {
      throw this.#unlinked(way)
    }
    const writes = ['create', 'update', 'patch'].includes(link.op) ? link.op : 'update'
    return {
      ...this.#of(way, link.op, link.action),
      filed: { op: def[way] ?? ('read' === way ? 'load' : writes), action: this.#slot },
    }
  }

  #of(way: 'read' | 'write', op: string, action: string, data?: Record<string, any>): HandleCall {
    return {
      entity: this.#entity,
      slot: this.#slot,
      op,
      select: { ...data, ...('' === action ? {} : { $action: action }) },
      direction: way,
    }
  }

  // The data of a read that sends some: the entity's match as it holds it, its
  // files among them, and over it what this one call adds.
  #data(op: string, omit: string[] = [], args?: any): Record<string, any> {
    if (null != args && !isMap(args)) {
      throw this.#error('request_args_invalid', 'The args option is a plain object: the fields ' +
        'that the operation "' + op + '" takes.')
    }
    const held = Object.entries(this.#entity._match || {}).filter(([name]) => !omit.includes(name))
    const { $action: _action, ...data }: Record<string, any> =
      { ...Object.fromEntries(held), ...args }
    return data
  }

  // Only a GET answers part of a file: any other read is asked for all of it.
  #whole(op: string, opts?: HandleOptions): void {
    const [code, what] = null != opts?.range ? ['binary_range_invalid', 'range'] :
      null != opts?.resume ? ['binary_resume_invalid', 'resume token'] :
        true === opts?.keepPartial ? ['binary_resume_invalid', 'keepPartial'] : []
    if (null != code) {
      throw this.#error(code, 'The binary slot "' + this.#slot + '" of entity "' +
        this.#entity.name + '" takes no ' + what + ': its operation "' + op +
        '" reads the file in one piece.')
    }
  }

  #known(): BinarySlotDef {
    if (null == this.#def) {
      throw this.#error('binary_slot_unknown', 'Entity "' + this.#entity.name +
        '" has no binary slot "' + this.#slot + '".')
    }
    return this.#def
  }

  #direction(way: 'read' | 'write'): BinarySlotDef {
    const def = this.#known()
    if (null == def[way]) {
      throw this.#refused(way, '.')
    }
    return def
  }

  #refused(way: string, why: string): Error {
    return this.#error('binary_slot_direction', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" cannot be ' +
      ('read' === way ? 'read' : 'written') + why)
  }

  #unlinked(way: string): Error {
    return this.#error('binary_feature_inactive', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" is ' + ('read' === way ? 'read' : 'written') +
      ' by a link: that needs the binary feature\'s indirect plugin, which this SDK does not ' +
      'have active.')
  }

  #inactive(what: string): Error {
    return this.#error('binary_feature_inactive', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" cannot ' +
      ('a range' === what ? 'read a range' : what) +
      ' without the binary feature; in core it answers bytes() and put().')
  }

  #error(code: string, msg: string): Error {
    return this.#entity._entctx.error(code, msg)
  }
}


export {
  BinaryHandle,
}

export type {
  BinaryLinkInfo,
  BinarySlotDef,
  HandleCall,
}
