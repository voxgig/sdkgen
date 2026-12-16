
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_py'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Python:**
\`\`\`python
result = client.direct({
    "path": ${lit(dx.path)},
    "method": "${dx.method}",
    "params": {${lit(dx.param)}: "example"},
})
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
