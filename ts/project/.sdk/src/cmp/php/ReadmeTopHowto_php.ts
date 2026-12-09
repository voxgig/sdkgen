
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('php', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**PHP:**
\`\`\`php
$result = $client->direct([
    "path" => ${lit(dx.path)},
    "method" => "${dx.method}",
    "params" => [${lit(dx.param)} => "example"],
]);
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
