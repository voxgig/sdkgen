
import Path from 'node:path'

import { isJunk } from './junk'


const OFF = /-jostraca-off$/


// The files a Copy of this folder with this `exclude` writes, by path within it.
function copiedFiles(ctx$: any, from: string, exclude: (string | RegExp)[] = []): string[] {
  const fs = ctx$.fs()
  const files: string[] = []

  const left = (path: string) => exclude.some((one) =>
    'string' === typeof one ? one === path : path.search(one) >= 0)

  const walk = (folder: string) => {
    for (const name of fs.readdirSync(Path.join(from, folder)).sort()) {
      const path = '' === folder ? name : folder + '/' + name
      if (isJunk(name) || OFF.test(name) || left(path)) continue

      if (fs.statSync(Path.join(from, path)).isDirectory()) {
        walk(path)
      }
      else {
        files.push(path)
      }
    }
  }

  walk('')
  return files
}


export {
  copiedFiles,
}
