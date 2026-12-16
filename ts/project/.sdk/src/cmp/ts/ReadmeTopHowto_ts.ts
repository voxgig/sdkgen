
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG, jsKey } from './Language_ts'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**TypeScript:**
\`\`\`ts
const result = await client.direct({
  path: ${lit(dx.path)},
  method: '${dx.method}',
  params: { ${jsKey(dx.param)}: 'example' },
})
if (result.ok) {
  console.log(result.data)
}
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
