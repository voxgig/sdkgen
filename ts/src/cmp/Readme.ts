
import { File, Content } from 'jostraca'
import { cmp } from '../helpers/component'


import { ReadmeIntro } from './ReadmeIntro'
import { ReadmeInstall } from './ReadmeInstall'
import { ReadmeShell } from './ReadmeShell'
import { ReadmeQuick } from './ReadmeQuick'
import { ReadmeAgentSetup } from './ReadmeAgentSetup'
import { ReadmeErrors } from './ReadmeErrors'
import { ReadmeStation } from './ReadmeStation'
import { ReadmeModel } from './ReadmeModel'
import { ReadmeEntity } from './ReadmeEntity'
import { ReadmeUnions } from './ReadmeUnions'
import { ReadmeHowto } from './ReadmeHowto'
import { ReadmeExplanation } from './ReadmeExplanation'
import { ReadmeFeatures } from './ReadmeFeatures'
import { ReadmeRef } from './ReadmeRef'


const Readme = cmp(function Readme(props: any) {
  const { target } = props
  const { model } = props.ctx$

  File({ name: 'README.md' }, () => {

    ReadmeIntro({ target })
    ReadmeInstall({ target })
    ReadmeShell({ target })
    ReadmeAgentSetup({ targets: [target] })
    ReadmeQuick({ target })
    ReadmeStation({ target })
    ReadmeErrors({ target })
    ReadmeHowto({ target })
    ReadmeModel({ target })
    ReadmeEntity({ target })
    ReadmeFeatures({ target })
    ReadmeUnions({ target })
    ReadmeExplanation({ target })

    Content(`
## Full Reference

See [REFERENCE.md](REFERENCE.md) for complete API reference
documentation including all method signatures, entity field schemas,
and detailed usage examples.
`)
  })

  // Generate separate reference documentation
  ReadmeRef({ target })
})


export {
  Readme
}
