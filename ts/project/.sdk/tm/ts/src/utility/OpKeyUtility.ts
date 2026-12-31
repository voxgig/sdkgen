import { Context } from '../types'


// The custom action a call names: `$action` in its own request argument,
// never in a response.
function opAction(ctx: Context): string | undefined {
  const op = ctx?.op || {}
  const req = 'data' === op.input ? ctx.reqdata : ctx.reqmatch
  const action = null == req ? undefined : req.$action
  return 'string' === typeof action && '' !== action ? action : undefined
}


// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
function opKeys(ctx: Context): string[] {
  const op = ctx?.op || {}
  const name = op.name || '_'
  const base = (op.entity || ctx?.entity?.name || '_') + '.' + name
  const action = opAction(ctx)
  return null == action ? [base, name, '*'] : [base + ':' + action, base, name, '*']
}



// The name a call is filed under for a consumer to read: its first key, with
// the caller's action cleaned as the field `action` of a record, so a key name
// masks it as well as a registered value.
function opFileKey(ctx: Context): string {
  const action = opAction(ctx)
  const keys = opKeys(ctx)
  if (null == action) {
    return keys[0]
  }
  const cleaned: any = ctx.utility.clean(ctx, { action })?.action
  return keys[1] + ':' + ('string' === typeof cleaned ? cleaned : action)
}


export {
  opAction,
  opFileKey,
  opKeys,
}
