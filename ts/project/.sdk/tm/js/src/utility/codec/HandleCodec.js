const { RAW_BODY } = require('../MediaUtility')
const { isMap } = require('../OptionUtility')

/** @typedef {{ action: string, read?: string, write?: string, omit?: string[] }} BinarySlotDef */
/** @typedef {Record<string, any>} HandleControl */
/** @typedef {Record<string, any>} HandleOptions */
/**
 * @typedef {{ entity: any, slot: string, op: string, select: Record<string, any>,
 *   direction: 'read' | 'write' }} BinaryCall
 */


// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point. In core only whole, in-memory bodies move;
// with the binary feature active, every call is the feature's, given
// `{ entity, slot, op, select, direction }`. A slot, as the entity component
// derived it from the model, is the action whose points move its bytes ('' for
// the entity's own) and the operations that read and write them:
// `{ action, read?, write?, omit? }`. A read that is no load sends the
// entity's match as its data, less the names in `omit`.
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
    const call = this.#call('write')
    const feature = this.#feature()
    if (null != feature) {
      return feature.put(call, source, opts, ctrl)
    }
    const transfer = { slot: this.#slot, direction: 'write' }
    await this.#entity[call.op]({ ...call.select, [RAW_BODY]: source },
      { ...(ctrl || {}), transfer })
    return this.#entity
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
      throw this.#inactive(what)
    }
    return feature
  }

  /**
   * @param {'read' | 'write'} way
   * @param {HandleOptions} [opts]
   * @returns {BinaryCall}
   */
  #call(way, opts) {
    const def = this.#direction(way)
    const op = /** @type {string} */ (def[way])
    const sends = 'read' === way && 'load' !== op
    if (sends) {
      this.#whole(op, opts)
    }
    return {
      entity: this.#entity,
      slot: this.#slot,
      op,
      select: {
        ...(sends ? this.#data(op, def.omit, opts?.args) : {}),
        ...('' === def.action ? {} : { $action: def.action }),
      },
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
      throw this.#error('binary_slot_direction', 'The binary slot "' + this.#slot +
        '" of entity "' + this.#entity.name + '" cannot be ' +
        ('read' === way ? 'read' : 'written') + '.')
    }
    return def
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