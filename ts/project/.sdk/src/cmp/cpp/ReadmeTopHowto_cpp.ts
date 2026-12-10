
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('cpp', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**${target.title}:**
\`\`\`cpp
Value result = client->direct(vmap({
    {"path", Value(${lit(dx.path)})},
    {"method", Value("${dx.method}")},
    {"params", vmap({{${lit(dx.param)}, Value("example")}})},
}));
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
