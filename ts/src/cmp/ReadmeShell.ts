
import { Content } from 'jostraca'

import { cmp } from '../helpers/component'
import { seriesList } from '../helpers/text'


// Names the Makefile recipes the target declares as needing a Unix shell.
const ReadmeShell = cmp(function ReadmeShell(props: any) {
  const { target } = props

  const unix: string[] = Object.values(target?.make?.unix ?? {})
    .filter((name: any) => 'string' === typeof name)
  if (0 === unix.length) return

  const names = seriesList(unix.map((name: string) => '`' + name + '`'))
  const recipes = 1 === unix.length ? 'recipe runs' : 'recipes run'

  Content(`
### On Windows

The Makefile's ${names} ${recipes} Unix shell commands: on Windows, run
${1 === unix.length ? 'it' : 'them'} from Git Bash or WSL. Its other recipes call the toolchain
directly and run from any shell, and each one names the command it runs.
`)
})


export {
  ReadmeShell
}
