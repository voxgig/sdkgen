const { RAW_BODY } = require('../MediaUtility')

/** @typedef {{ action: string, read?: string, write?: string }} BinarySlotDef */
/** @typedef {Record<string, any>} HandleControl */


// An entity's named bytes. Each call is one run of the entity's own
// operation on the slot's point; in core only whole, in-memory bodies move.
// A slot, as the entity component derived it from the model, is the action
// whose points move its bytes ('' for the entity's own) and the operations
// that read and write them: `{ action, read?, write? }`.
class BinaryHandle {
  /** @type {any} */
  #entity
  /** @type {string} */
  #slot
  /** @type {BinarySlotDef | undefined} */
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

  /** @returns {string} */
  get name() {
    return this.#slot
  }

  // The whole body, within maxBuffer.
  /**
   * @param {{ range?: any }} [opts]
   * @param {HandleControl} [ctrl]
   * @returns {Promise<Uint8Array>}
   */
  async bytes(opts, ctrl) {
    if (null != opts?.range) {
      throw this.#inactive('a range')
    }
    const def = this.#direction('read')
    /** @type {Record<string, any>} */
    const transfer = { slot: this.#slot, direction: 'read' }
    await this.#entity[/** @type {string} */ (def.read)](this.#select(def), { ...(ctrl || {}), transfer })
    return transfer.bytes ?? new Uint8Array(0)
  }

  // Sends in-memory content as the slot's body; resolves to the entity.
  /**
   * @param {any} source
   * @param {HandleControl} [ctrl]
   * @returns {Promise<any>}
   */
  async put(source, ctrl) {
    const def = this.#direction('write')
    const transfer = { slot: this.#slot, direction: 'write' }
    await this.#entity[/** @type {string} */ (def.write)]({ ...this.#select(def), [RAW_BODY]: source },
      { ...(ctrl || {}), transfer })
    return this.#entity
  }

  /**
   * @param {any[]} _args
   * @returns {Promise<never>}
   */
  async save(..._args) {
    throw this.#inactive('save')
  }

  /**
   * @param {any[]} _args
   * @returns {never}
   */
  stream(..._args) {
    throw this.#inactive('stream')
  }

  /**
   * @param {any[]} _args
   * @returns {Promise<never>}
   */
  async open(..._args) {
    throw this.#inactive('open')
  }

  /**
   * @param {BinarySlotDef} def
   * @returns {Record<string, any>}
   */
  #select(def) {
    return '' === def.action ? {} : { $action: def.action }
  }

  /**
   * @param {'read' | 'write'} way
   * @returns {BinarySlotDef}
   */
  #direction(way) {
    const def = this.#def
    if (null == def) {
      throw this.#error('binary_slot_unknown', 'Entity "' + this.#entity.name +
        '" has no binary slot "' + this.#slot + '".')
    }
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
