
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

import { LANG } from './Language_elixir'

const lit = (text: any): string => stringLiteral(LANG, String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { ctx$: { model } } = props
  const dx = directRoute(model)

  const Name = model.const.Name

  Content(`**Elixir:**
\`\`\`elixir
result = ${Name}.direct(sdk, ${Name}.Helpers.deep(%{
  "path" => ${lit(dx.path)},
  "method" => "${dx.method}",
  "params" => %{${lit(dx.param)} => "example"}
}))
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
