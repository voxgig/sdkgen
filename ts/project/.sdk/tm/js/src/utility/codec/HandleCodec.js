const { asSource } = require('../BinaryUtility')
const { RAW_BODY } = require('../MediaUtility')
const { isMap } = require('../OptionUtility')

/** @typedef {{ op: string, action: string }} BinaryLinkDef */
/**
 * @typedef {{ action: string, read?: string, write?: string, omit?: string[], max?: number,
 *   link?: { read?: BinaryLinkDef, write?: BinaryLinkDef } }} BinarySlotDef
 */
// Where a slot's bytes move, as an answer states it. Those of a write go in
// a form where it has `file`: after its fields, as the part of that name.
/**
 * @typedef {{ url: string, method: string, headers: Record<string, string>,
 *   fields?: Record<string, any>, file?: string, expires?: string }} BinaryLinkInfo
 */
/** @typedef {Record<string, any>} HandleControl */
/** @typedef {Record<string, any>} HandleOptions */
/**
 * @typedef {{ entity: any, slot: string, op: string, select: Record<string, any>,
 *   direction: 'read' | 'write', filed?: { op: string, action: string } }} BinaryCall
 */


// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's. A slot is the
// action whose points move its bytes ('' for the entity's own), the operations
// that read and write them, the most bytes that write takes, and, by
// direction, the operation that hands out a link to them. A read that is no
// load sends the entity's match as its data, less the names in `omit`.
class BinaryHandle {
  #entity
  #slot
  #def

  /**
   * @param {any} entity
   * @param {Record<string, BinarySlotDef>} slots
   * @param {string} [slot]
   */
  constructor(entity, slots, slot) {
    this.#entity = entity
    this.#slot = null == slot ? '' : String(slot)
    this.#def = Object.prototype.hasOwnProperty.call(slots, this.#slot) ?
      slots[this.#slot] : undefined
  }

  get name() {
    return this.#slot
  }

  // The whole body, or one range of it, within maxBuffer.
  /**
   * @param {HandleOptions & { range?: any }} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<Uint8Array>}
   */
  async bytes(opts, ctrl) {
    const call = this.#call('read', opts)
    const feature = this.#feature()
    if (null != feature) {
      return feature.bytes(call, opts, ctrl)
    }
    if (null != opts?.range) {
      throw this.#inactive('a range')
    }
    /** @type {Record<string, any>} */
    const transfer = { slot: this.#slot, direction: 'read' }
    await this.#entity[call.op](call.select, { ...(ctrl || {}), transfer })
    return transfer.bytes ?? new Uint8Array(0)
  }

  // Sends a source as the slot's body; resolves to the entity.
  /**
   * @param {any} source
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async put(source, opts, ctrl) {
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
  /**
   * @param {'read' | 'write'} way
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<BinaryLinkInfo>}
   */
  async link(way, opts, ctrl) {
    const call = this.#linked(way)
    return this.#feature().link(call, opts, ctrl)
  }

  // The body as it arrives, at constant memory.
  /**
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async stream(opts, ctrl) {
    return this.#feature('stream').stream(this.#call('read', opts), opts, ctrl)
  }

  /**
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async open(opts, ctrl) {
    return this.#feature('open').stream(this.#call('read', opts), opts, ctrl)
  }

  // The body copied into a WritableStream or a callback; resolves to the entity.
  /**
   * @param {any} sink
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async pipe(sink, opts, ctrl) {
    return this.#feature('pipe').pipe(this.#call('read', opts), sink, opts, ctrl)
  }

  // The body written to the caller's path; resolves to the entity.
  /**
   * @param {string} path
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async save(path, opts, ctrl) {
    return this.#feature('save').save(this.#call('read', opts), path, opts, ctrl)
  }

  // Under the server's name, once made safe; resolves to the entity.
  /**
   * @param {string} dir
   * @param {HandleOptions} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async saveInto(dir, opts, ctrl) {
    return this.#feature('saveInto').saveInto(this.#call('read', opts), dir, opts, ctrl)
  }

  // What the server said of the last completed transfer of this slot.
  /** @returns {Record<string, any> | undefined} */
  info() {
    this.#known()
    return this.#entity._client?._binary?.info(this.#entity, this.#slot)
  }

  // The resume token of this slot's last download kept partial, if any.
  /** @returns {string | undefined} */
  token() {
    this.#known()
    return this.#entity._client?._binary?.token?.(this.#entity, this.#slot)
  }

  /**
   * @param {string} [what]
   * @returns {any}
   */
  #feature(what) {
    const feature = this.#entity._client?._binary
    if (null == feature && null != what) {
      const def = this.#def
      throw null != def && null == def.read && null != def.link?.read ?
        this.#unlinked('read') : this.#inactive(what)
    }
    return feature
  }

  /**
   * @param {'read' | 'write'} way
   * @param {HandleOptions} [opts]
   * @param {any} [source]
   * @returns {BinaryCall}
   */
  #call(way, opts, source) {
    const def = this.#known()
    if (null != def.link?.[way] && (null == def[way] || this.#over(def, source))) {
      return this.#linked(way)
    }
    const op = /** @type {string} */ (this.#direction(way)[way])
    if ('write' === way || 'load' === op) {
      return this.#of(way, op, def.action)
    }
    this.#whole(op, opts)
    return this.#of(way, op, def.action, this.#data(op, def.omit, opts?.args))
  }

  // More than the direct write takes, which goes by the link where this SDK can.
  /**
   * @param {BinarySlotDef} def
   * @param {any} source
   * @returns {boolean}
   */
  #over(def, source) {
    return null != def.max && def.max < (asSource(source)?.size ?? 0) && this.#links()
  }

  /** @returns {boolean} */
  #links() {
    return 'function' === typeof this.#feature()?.source?.('link')
  }

  // The call that gets the slot's link, filed as the one it stands for.
  /**
   * @param {'read' | 'write'} way
   * @returns {BinaryCall}
   */
  #linked(way) {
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

  /**
   * @param {'read' | 'write'} way
   * @param {string} op
   * @param {string} action
   * @param {Record<string, any>} [data]
   * @returns {BinaryCall}
   */
  #of(way, op, action, data) {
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
  /**
   * @param {string} op
   * @param {string[]} [omit]
   * @param {any} [args]
   * @returns {Record<string, any>}
   */
  #data(op, omit = [], args) {
    if (null != args && !isMap(args)) {
      throw this.#error('request_args_invalid', 'The args option is a plain object: the fields ' +
        'that the operation "' + op + '" takes.')
    }
    const held = Object.entries(this.#entity._match || {}).filter(([name]) => !omit.includes(name))
    const { $action: _action, ...data } = { ...Object.fromEntries(held), ...args }
    return data
  }

  // Only a GET answers part of a file: any other read is asked for all of it.
  /**
   * @param {string} op
   * @param {HandleOptions} [opts]
   * @returns {void}
   */
  #whole(op, opts) {
    const [code, what] = null != opts?.range ? ['binary_range_invalid', 'range'] :
      null != opts?.resume ? ['binary_resume_invalid', 'resume token'] :
        true === opts?.keepPartial ? ['binary_resume_invalid', 'keepPartial'] : []
    if (null != code) {
      throw this.#error(code, 'The binary slot "' + this.#slot + '" of entity "' +
        this.#entity.name + '" takes no ' + what + ': its operation "' + op +
        '" reads the file in one piece.')
    }
  }

  /** @returns {BinarySlotDef} */
  #known() {
    if (null == this.#def) {
      throw this.#error('binary_slot_unknown', 'Entity "' + this.#entity.name +
        '" has no binary slot "' + this.#slot + '".')
    }
    return this.#def
  }

  /**
   * @param {'read' | 'write'} way
   * @returns {BinarySlotDef}
   */
  #direction(way) {
    const def = this.#known()
    if (null == def[way]) {
      throw this.#refused(way, '.')
    }
    return def
  }

  /**
   * @param {string} way
   * @param {string} why
   * @returns {Error}
   */
  #refused(way, why) {
    return this.#error('binary_slot_direction', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" cannot be ' +
      ('read' === way ? 'read' : 'written') + why)
  }

  /**
   * @param {string} way
   * @returns {Error}
   */
  #unlinked(way) {
    return this.#error('binary_feature_inactive', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" is ' + ('read' === way ? 'read' : 'written') +
      ' by a link: that needs the binary feature\'s indirect plugin, which this SDK does not ' +
      'have active.')
  }

  /**
   * @param {string} what
   * @returns {Error}
   */
  #inactive(what) {
    return this.#error('binary_feature_inactive', 'The binary slot "' + this.#slot +
      '" of entity "' + this.#entity.name + '" cannot ' +
      ('a range' === what ? 'read a range' : what) +
      ' without the binary feature; in core it answers bytes() and put().')
  }

  /**
   * @param {string} code
   * @param {string} msg
   * @returns {Error}
   */
  #error(code, msg) {
    return this.#entity._entctx.error(code, msg)
  }
}


module.exports = {
  BinaryHandle,
}