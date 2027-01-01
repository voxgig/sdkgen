
import * as Path from 'node:path'

import {
  cmp, camelify, names,
  File, Folder, Fragment,
  entityClassName, entityCollection, entitySlots, linkedSlotOptions, entitySession,
} from '@voxgig/sdkgen'

import {
  KIT,
  getModelPath
} from '@voxgig/apidef'

import { EntityOperation } from './EntityOperation_perl'


const Entity = cmp(function Entity(props: any) {
  const { model, stdrep } = props.ctx$
  const { target, entity } = props

  // Collision-free entity CLASS name (see entityClassName): normally
  // `<Name>Entity`, disambiguated when it would clash with another entity's
  // data-type name. The snake-cased source-file name is unaffected.
  const entityColl = entityCollection(model)
  const cls = entityClassName(entity, entityColl)

  const entrep = {
    ...stdrep,
  }

  names(entrep, entity.Name, 'EntityName')

  const ff = Path.normalize(__dirname + '/../../../src/cmp/perl/fragment/')

  const slotOptions = linkedSlotOptions(model, target)
  const slots = entitySlots(entity, slotOptions)
  const slotDefs = Object.fromEntries(slots.map(({ name, ...def }: any) => [name, def]))
  const named = slots.filter((slot: any) => '' !== slot.name).map((slot: any) => slot.name)

  const binaryImport = 0 === slots.length ? '' :
    `require(Cwd::abs_path("$__dir/../utility/codec/handle.pm"));

my $BINARY_SLOTS = ${perlHash(slotDefs, '')};
`

  const binarySlot = 0 === slots.length ? '' :
    `# An entity's bytes never enter its data: they are reached by slot` +
    (0 === named.length ? '.' : ', one of ' + named.map(q).join(', ') +
      (named.length < slots.length ? ', or none for its own' : '') + '.') + `
sub binary {
  my ($self, $slot) = @_;
  return ${model.const.Name}BinaryHandle->new($self, $BINARY_SLOTS, $slot);
}
`

  const session = entitySession(entity, slotOptions)
  const parts = 'parts' === session?.dialect
  // The record that completes an upload in parts, which send() answers.
  const answers = null != session && 'complete' in session ? session.complete?.accessor : undefined

  const sessionDriver = null == session ? '' :
    `${parts ?
      `# An upload in parts: send() moves a whole source in numbered parts, each by an
# operation of the API, completes the upload where an operation does, and returns
# the ${answers ?? entity.Name} entity that holds the answer.` :
      `# An upload session: send() moves a whole source through the entity's own
# operations, from the offset the server holds, and returns the entity.`} It is a
# method, reached only as $entity->send(...), which never meets perl's built-in send().
sub send {
  my ($self, $source, $opts, $ctrl) = @_;
  return $self->_binary_session->{send}->($source, $opts, $ctrl);
}

# What resumes this session in another process: plain data, and a capability.
sub token {
  my ($self) = @_;
  return $self->_binary_session->{token}->();
}

sub resume {
  my ($self, $token) = @_;
  return $self->_binary_session->{resume}->($token);
}

sub _binary_session {
  my ($self) = @_;
  my $feature = $self->{_client}{_binary};
  die $self->{_entctx}->make_error('binary_feature_inactive', ${q('Entity "' + entity.name + '" is an upload ')}
    . 'session: send(), token() and resume() need the binary feature.') unless $feature;
  return $feature->session($self, ${perlHash(parts ? { dialect: 'parts' } : session, '  ')});
}
`

  Folder({ name: 'entity' }, () => {

    File({ name: entity.name + '_entity.pm' }, () => {

      const opnames = Object.keys(entity.op || {})

      const opfrags =
        (['load', 'list', 'create', 'update', 'patch', 'remove']
          .reduce((a: any, opname: string) =>
          (a['# #' + camelify(opname) + 'Op'] =
            !opnames.includes(opname) ? '' : ({ indent }: any) => {
              EntityOperation({ ff, opname, indent, entity, entrep })
            }, a), {}))

      Fragment({
        from: ff + 'Entity.fragment.pm',
        replace: {
          ...entrep,
          ProjectName: model.const.Name,
          EntityName: entity.Name,
          entityname: entity.name,

          EntyClass: cls,

          '# #BinaryImport\n': binaryImport,
          '# #BinarySlot\n': binarySlot,
          '# #SessionDriver\n': sessionDriver,

          // Feature-hook markers. jostraca's built-in `#Name-Tag` pattern is
          // hardcoded to `//` comments, so the Perl fragment's
          // `# #<Name>-Hook` marker lines never matched it and the pipeline
          // hooks (PrePoint, PreRequest, ...) were silently dropped from the
          // generated op runner. Match the `#`-comment form explicitly.
          '/(?<indent>[ \\t]*)#[ \\t]*#(?<name>[A-Za-z0-9]+)-Hook[ \\t]*\\n?/':
            ({ name, indent }: any) =>
              `${indent}$utility->{feature_hook}->($ctx, "${name}");\n`,

          ...opfrags,
        }
      })

    })
  })
})

function q(text: string): string {
  return "'" + text.replace(/\\/g, '\\\\').replace(/'/g, "\\'") + "'"
}


function perlHash(value: any, indent: string): string {
  if ('object' !== typeof value || null == value) {
    return 'string' === typeof value ? q(value) : true === value ? '1' : false === value ? '0' :
      String(value ?? 'undef')
  }
  if (Array.isArray(value)) {
    return '[' + value.map((item) => perlHash(item, indent)).join(', ') + ']'
  }
  const keys = Object.keys(value)
  if (0 === keys.length) {
    return '{}'
  }
  return '{\n' + keys.map((key) => indent + '  ' + q(key) + ' => ' +
    perlHash(value[key], indent + '  ') + ',').join('\n') + '\n' + indent + '}'
}


export {
  Entity
}
