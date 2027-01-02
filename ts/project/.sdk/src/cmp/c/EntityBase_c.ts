
import * as Path from 'node:path'

import {
  Content,
  File,
  Folder,
  Fragment,
  cmp,
  each,
  entitySlots, linkedSlotOptions,
  entitySession,
} from '@voxgig/sdkgen'


import {
  KIT,
  getModelPath,
} from '@voxgig/apidef'


import { cIdent } from './utility_c'
import { cEntityName } from './Language_c'


// core/entity_base.{h,c} — what the entities share, and core/api.h — the per-API
// public header: declares each entity's constructor and its SDK accessor (twin of
// the rust entity/mod.rs index). Every generated .c and every test includes the
// second (it includes sdk.h in turn).
const EntityBase = cmp(async function EntityBase(props: any) {
  const { model, stdrep } = props.ctx$
  const { target } = props

  const Name = model.const.Name
  const ident = cIdent(model)
  const guard = ident.toUpperCase().replace(/[^A-Z0-9_]/g, '_') + '_API_H'

  const entity = getModelPath(model, `main.${KIT}.entity`)

  Folder({ name: 'core' }, () => {
    for (const [name, fragment] of [['entity_base.h', 'EntityBase.fragment.h'],
      ['entity_base.c', 'EntityBase.fragment.c']]) {
      File({ name }, () => {
        Fragment({
          from: Path.normalize(__dirname + '/../../../src/cmp/c/fragment/' + fragment),
          replace: {
            ...stdrep,
            ProjectName: Name,

            '#Entity-Hook': ({ name, indent }: any) =>
              Content({ indent }, `feature_hook_util(ctx, "${name}");`),
          }
        })
      })
    }

    File({ name: 'api.h' }, () => {
      Content(`// ${Name} SDK public API (generated).

#ifndef ${guard}
#define ${guard}

#include "sdk.h"

`)
      each(entity, (ent: any) => {
        const evar = cEntityName(ent.name)
        Content(`// ${ent.Name} entity.
Entity* ${evar}_entity_new(${Name}SDK* client, voxgig_value* entopts);
Entity* ${ident}_${evar}(${Name}SDK* client, voxgig_value* entopts);
voxgig_value* ${evar}_stream(Entity* e, const char* action, voxgig_value* args, voxgig_value* callopts, PNError** err);
`)
        if (0 < entitySlots(ent, linkedSlotOptions(model, target)).length) {
          Content(`BinaryHandle ${evar}_binary(Entity* e, const char* slot);
`)
        }
        if (null != entitySession(ent)) {
          Content(`Entity* ${evar}_send(Entity* e, BinarySource source, voxgig_value* opts, voxgig_value* ctrl, PNError** err);
BinarySessionToken* ${evar}_token(Entity* e, PNError** err);
Entity* ${evar}_resume(Entity* e, const BinarySessionToken* token, PNError** err);
`)
        }
      })

      Content(`
// The entity named \`name\` bound to this client, NULL when there is none.
Entity* sdk_entity(${Name}SDK* client, const char* name, voxgig_value* entopts);

#endif // ${guard}
`)
    })
  })
})


export {
  EntityBase
}
