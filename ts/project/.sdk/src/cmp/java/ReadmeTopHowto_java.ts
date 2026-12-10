
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('java', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Java:**
\`\`\`java
Map<String, Object> result = client.direct(Map.of(
    "path", ${lit(dx.path)},
    "method", "${dx.method}",
    "params", Map.of(${lit(dx.param)}, "example")));
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
