
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('rust', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Rust:**
\`\`\`rust
let result = client.direct(jo(vec![
    ("path", Value::str(${lit(dx.path)})),
    ("method", Value::str("${dx.method}")),
    ("params", jo(vec![(${lit(dx.param)}, Value::str("example"))])),
]));
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
