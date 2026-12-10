
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('scala', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Scala:**
\`\`\`scala
val result = client.direct(java.util.Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", java.util.Map.of(${lit(dx.param)}, "example")))
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
