
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_clojure'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Clojure:**
\`\`\`clojure
(def result
  (api/direct client
    (vs/jm "path" ${lit(dx.path)}
           "method" "${dx.method}"
           "params" (vs/jm ${lit(dx.param)} "example"))))
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
