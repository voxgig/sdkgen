
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_ocaml'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**OCaml:**
\`\`\`ocaml
let result = Sdk_client.direct client (jo [
    ("path", Str ${lit(dx.path)});
    ("method", Str "${dx.method}");
    ("params", jo [(${lit(dx.param)}, Str "example")]);
]) in
ignore result
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
