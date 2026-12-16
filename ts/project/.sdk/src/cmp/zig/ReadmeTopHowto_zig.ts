
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_zig'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Zig:**
\`\`\`zig
const result = client.direct(h.jo(&.{
    .{ "path", h.vstr(${lit(dx.path)}) },
    .{ "method", h.vstr("${dx.method}") },
    .{ "params", h.jo(&.{.{ ${lit(dx.param)}, h.vstr("example") }}) },
}));
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
