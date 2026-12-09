
import { cmp, Content, directRoute, luaKey, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('lua', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Lua:**
\`\`\`lua
local result, err = client:direct({
  path = ${lit(dx.path)},
  method = "${dx.method}",
  params = { ${luaKey(dx.param)} = "example" },
})
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
