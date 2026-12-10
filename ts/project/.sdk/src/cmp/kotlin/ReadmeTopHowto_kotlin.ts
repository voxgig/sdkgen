
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('kotlin', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Kotlin:**
\`\`\`kotlin
val result = client.direct(mutableMapOf<String, Any?>(
    "path" to ${lit(dx.path)},
    "method" to "${dx.method}",
    "params" to mapOf(${lit(dx.param)} to "example")))
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
