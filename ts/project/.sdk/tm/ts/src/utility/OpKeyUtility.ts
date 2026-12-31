import { Context } from '../types'


// The custom action a call names: `$action` in its own request argument,
// never in a response.
function opAction(ctx: Context): string | undefined {
  const op = ctx?.op || {}
  const req = 'data' === op.input ? ctx.reqdata : ctx.reqmatch
  const action = null == req ? undefined : req.$action
  return 'string' === typeof action && '' !== action ? action : undefined
}


type Filed = { op: string, action?: string }


function opCalled(ctx: Context): Filed {
  return { op: ctx?.op?.name || '_', action: opAction(ctx) }
}


// A file that a link moves is filed as its slot's own operation.
function opFiled(ctx: Context): Filed {
  const filed = ctx?.transfer?.filed
  return null == filed?.op ? opCalled(ctx) : { op: filed.op, action: filed.action || undefined }
}


function opsHeld(ctx: Context): Filed[] {
  return [opCalled(ctx), opFiled(ctx)]
}


// The keys an operation is looked up and filed by, most specific first:
// `<entity>.<op>:<action>`, `<entity>.<op>`, `<op>`, `*`.
function opKeys(ctx: Context, { op, action }: Filed = opCalled(ctx)): string[] {
  const base = (ctx?.op?.entity || ctx?.entity?.name || '_') + '.' + op
  return null == action ? [base, op, '*'] : [base + ':' + action, base, op, '*']
}


// The name a call is filed under for a consumer to read: its first key, with
// the caller's action cleaned as the field `action` of a record, so a key name
// masks it as well as a registered value.
function opFileKey(ctx: Context): string {
  const filed = opFiled(ctx)
  const { action } = filed
  const keys = opKeys(ctx, filed)
  if (null == action) {
    return keys[0]
  }
  const cleaned: any = ctx.utility.clean(ctx, { action })?.action
  return keys[1] + ':' + ('string' === typeof cleaned ? cleaned : action)
}


export {
  opAction,
  opFiled,
  opFileKey,
  opKeys,
  opsHeld,
}
