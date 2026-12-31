/** @typedef {InstanceType<typeof import('../types').Context>} Context */
/** @typedef {{ op: string, action?: string }} Filed */

// The custom action a call names: `$action` in its own request argument,
// never in a response.
/**
 * @param {Context} ctx
 * @returns {string | undefined}
 */
function opAction(ctx) {
  const op = ctx?.op || {}
  const req = 'data' === op.input ? ctx.reqdata : ctx.reqmatch
  const action = null == req ? undefined : req.$action
  return 'string' === typeof action && '' !== action ? action : undefined
}


/**
 * @param {Context} ctx
 * @returns {Filed}
 */
function opCalled(ctx) {
  return { op: ctx?.op?.name || '_', action: opAction(ctx) }
}


// A file that a link moves is filed as its slot's own operation.
/**
 * @param {Context} ctx
 * @returns {Filed}
 */
function opFiled(ctx) {
  const filed = ctx?.transfer?.filed
  return null == filed?.op ? opCalled(ctx) : { op: filed.op, action: filed.action || undefined }
}


/**
 * @param {Context} ctx
 * @returns {Filed[]}
 */
function opsHeld(ctx) {
  return [opCalled(ctx), opFiled(ctx)]
}


// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
/**
 * @param {Context} ctx
 * @param {Filed} [filed]
 * @returns {string[]}
 */
function opKeys(ctx, { op, action } = opCalled(ctx)) {
  const base = (ctx?.op?.entity || ctx?.entity?.name || '_') + '.' + op
  return null == action ? [base, op, '*'] : [base + ':' + action, base, op, '*']
}


// The name a call is filed under for a consumer to read: its first key, with
// the caller's action cleaned as the field `action` of a record, so a key name
// masks it as well as a registered value.
/**
 * @param {Context} ctx
 * @returns {string}
 */
function opFileKey(ctx) {
  const filed = opFiled(ctx)
  const { action } = filed
  const keys = opKeys(ctx, filed)
  if (null == action) {
    return keys[0]
  }
  const cleaned = ctx.utility.clean(ctx, { action })?.action
  return keys[1] + ':' + ('string' === typeof cleaned ? cleaned : action)
}


module.exports = {
  opAction,
  opFiled,
  opFileKey,
  opKeys,
  opsHeld,
}
