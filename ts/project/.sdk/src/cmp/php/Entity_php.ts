
import * as Path from 'node:path'

import {
  cmp, each, camelify, names,
  File, Content, Folder, Fragment, Line, FeatureHook, Slot,
  entityClassName, entityCollection, entitySlots, entitySession, entityMatchFiles, sendsData,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_php'
import { ownLibraries } from './utility_php'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, disambiguated when it would clash with another entity's
  // data-type name, compared as PHP does, ignoring case. The snake-cased
  // source-file name is unaffected.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl, true)

  const entrep = {
    ...stdrep,
    ...ownLibraries(model),
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/php/fragment/')

  // Entity files go to entity/ folder
  Folder({ name: 'entity' }, () => {

    File({ name: entity.name + '_entity.' + target.ext }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['// #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ? '' : ({ indent }: any) => {
              EntityOperation({ ff, opname, indent, entity, entrep })
            }, a), {}))

      // The entity's binary slots, by name; '' is its own bytes, reached with no name.
      const slots = entitySlots(entity)
      const session = entitySession(entity)
      const slotDefs = Object.fromEntries(slots.map((slot: any) => [slot.name, {
        action: slot.action,
        ...(null == slot.read ? {} : { read: slot.read }),
        ...(null == slot.write ? {} : { write: slot.write }),
        ...(null == slot.omit ? {} : { omit: slot.omit }),
      }]))
      // A match that a handle sends as data keeps its files as they came.
      const made = slots.some(sendsData)
      const shown = 'ProjectNamePlain::shownMatch($this->_match, [' +
        entityMatchFiles(entity).map(phpString).join(', ') + '])'
      const matchrep = !made ? {} : {
        'ProjectNamePlain::matchCopy': model.const.Name + 'Plain::keptMatch',
        'Struct::clone($this->_match)': shown.replace('ProjectName', model.const.Name),
        "'match' => $this->_match,": "'match' => " + shown.replace('ProjectName', model.const.Name) + ',',
      }
      const named = slots.map((slot: any) => slot.name).filter((name: string) => '' !== name)
      const param = 0 === named.length ? '' : named.length < slots.length ? '?string $slot = null' : 'string $slot'
      const slotDoc = 0 === named.length ? '' : '     * @param ' + (named.length < slots.length ? '?' : '') +
        'string $slot One of ' + named.map((name: string) => phpString(name)).join(', ') +
        (named.length < slots.length ? ', or null for its own bytes' : '') + '.\n'

      Fragment({
        from: ff + 'Entity.fragment.php',
        replace: {
          ...entrep,
          ...matchrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          // Class token decoupled from the EntityName data-type token in
          // Entity.fragment.php so the class can be renamed independently.
          EntyClass: cls,

          '#Entity-Hook': ({ name, indent }: any) =>
            Content({ indent }, `($utility->feature_hook)($ctx, "${name}");`),

          '// #BinaryRequire': 0 === slots.length ? '' :
            `require_once __DIR__ . '/../utility/codec/HandleCodec.php';`,

          '// #BinarySlot': 0 === slots.length ? '' : `private const BINARY_SLOTS = ${phpArray(slotDefs, '    ')};

    /**
     * An entity's bytes never enter its data: they are reached by slot.
${slotDoc}     */
    public function binary(${param}): ${model.const.Name}BinaryHandle
    {
        return new ${model.const.Name}BinaryHandle($this, self::BINARY_SLOTS${
            '' !== param ? ', $slot' : made ? ', null' : ''}${made ? ', fn (): array => $this->_match' : ''});
    }`,

          '// #SessionDriver': null == session ? '' : sessionDriver(entity, session),

          ...opfrags,
        }
      })

    })
  })
})


// A plain PHP object has no send of its own to meet.
function sessionDriver(entity: any, session: any): string {
  return `private const BINARY_SESSION = ${phpArray(session, '    ')};

    // An upload session: send() moves a whole source, from the offset the server holds.
    public function send(mixed $source, ?array $opts = null, ?array $ctrl = null): self
    {
        return ($this->_binary_session()['send'])($source, $opts, $ctrl);
    }

    // What resumes this session in another process: plain data, and a capability.
    public function token(): array
    {
        return ($this->_binary_session()['token'])();
    }

    public function resume(mixed $token): self
    {
        return ($this->_binary_session()['resume'])($token);
    }

    private function _binary_session(): array
    {
        $feature = $this->_client->_binary ?? null;
        if (null === $feature) {
            throw $this->_entctx->make_error('binary_feature_inactive', ${phpString('Entity "' + entity.name +
              '" is an upload session: send(), token() and resume() need the binary feature.')});
        }
        return $feature->session($this, self::BINARY_SESSION);
    }`
}


function phpString(text: string): string {
  return "'" + text.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


// A PHP array literal of string keys and values, for a constant table.
function phpArray(value: any, indent: string): string {
  if ('object' !== typeof value || null == value) {
    return phpString(String(value))
  }
  if (Array.isArray(value)) {
    return '[' + value.map((item) => phpArray(item, indent)).join(', ') + ']'
  }
  const keys = Object.keys(value)
  if (0 === keys.length) {
    return '[]'
  }
  return '[\n' + keys.map((key) => indent + '    ' + phpString(key) + ' => ' +
    phpArray(value[key], indent + '    ') + ',').join('\n') + '\n' + indent + ']'
}


export {
  Entity
}
