
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_c'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**C:**
\`\`\`c
PNError* err = NULL;
voxgig_value* result = sdk_direct(client, cmap(3,
    "path", v_str(${lit(dx.path)}),
    "method", v_str("${dx.method}"),
    "params", cmap(1, ${lit(dx.param)}, v_str("example"))), &err);
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
