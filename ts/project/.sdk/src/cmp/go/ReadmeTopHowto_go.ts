
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('go', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**Go:**
\`\`\`go
result, err := client.Direct(map[string]any{
    "path":   ${lit(dx.path)},
    "method": "${dx.method}",
    "params": map[string]any{${lit(dx.param)}: "example"},
})
if err != nil {
    panic(err)
}
fmt.Println(result)
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
