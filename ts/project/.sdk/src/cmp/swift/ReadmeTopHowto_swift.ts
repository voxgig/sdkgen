
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('swift', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Swift:**
\`\`\`swift
let result = client.direct(VMap([
    ("path", .string(${lit(dx.path)})),
    ("method", .string("${dx.method}")),
    ("params", .map([(${lit(dx.param)}, .string("example"))])),
]))
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
