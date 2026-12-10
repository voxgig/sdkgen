import { Content } from 'jostraca'
import { KIT } from '@voxgig/apidef'

import { cmp } from '../helpers/component'
import { fact } from '../helpers/facts'
import { optionPath } from '../helpers/optionkey'


// The servers a caller chooses between by name. One server leaves no choice.
const ReadmeRefServers = cmp(function ReadmeRefServers(props: any) {
  const { model } = props.ctx$

  const servers = fact(model.main[KIT], 'servers')
  const server = optionPath(model, 'server.name')
  const base = optionPath(model, 'base')
  if (servers.length < 2 || null == server) {
    return
  }

  const cell = (text: string) => '`' + String(text).replace(/\|/g, '\\|') + '`'

  Content(`
### Servers

The API declares these servers. Pass a name from the table as the \`${server}\`
option to send each request to that server's URL. ${null == base ? 'Without it' :
    `A \`${base}\` option wins over
it, and with neither`} the client uses the first server.

| Name | URL |
| --- | --- |
${servers.map((s: any) => '| ' + cell(s.name) + ' | ' + cell(s.url) + ' |').join('\n')}

`)
})


export {
  ReadmeRefServers
}
