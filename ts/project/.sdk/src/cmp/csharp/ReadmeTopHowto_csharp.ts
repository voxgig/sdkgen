
import { cmp, Content, directRoute, stringLiteral } from '@voxgig/sdkgen'

const lit = (text: any): string => stringLiteral('csharp', String(text))



const ReadmeTopHowto = cmp(function ReadmeTopHowto(props: any) {
  const { target } = props
  const dx = directRoute(props.ctx$.model)

  Content(`**C#:**
\`\`\`csharp
var result = client.Direct(new Dictionary<string, object?>
{
    ["path"] = ${lit(dx.path)},
    ["method"] = "${dx.method}",
    ["params"] = new Dictionary<string, object?> { [${lit(dx.param)}] = "example" },
});
\`\`\`

`)

})


export {
  ReadmeTopHowto
}
