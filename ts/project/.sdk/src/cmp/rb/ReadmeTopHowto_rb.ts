
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('rb', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Ruby:**
\`\`\`ruby
result = client.direct({
  "path" => ${lit(dx.path)},
  "method" => "${dx.method}",
  "params" => { ${lit(dx.param)} => "example" },
})
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
