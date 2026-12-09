
import { cmp, Content, directRoute, jsKey, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('ts', String(text))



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
